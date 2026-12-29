///|
async fn perform(case : Case) -> Result_ {
  let schema = @reference.Service::new() catch {
    e =>
      raise @wire.StatusError(
        Internal,
        "the conformance definitions: " + e.to_string(),
      )
  }
  let path = "/" + case.service + "/" + case.method_name
  // The request's own type URL names the message better than the stream type does: a case may
  // carry a message whose type is not the one its method is declared with.
  // The schema keys its messages by their fully-qualified name with the leading dot that a
  // protobuf reference uses.
  let request_input = if case.type_url.length() > 0 {
    dotted(last_segment(case.type_url))
  } else {
    request_type(case)
  }
  let response_output = response_type(case)
  // The request messages in the codec the case asked for.
  let messages : Array[Bytes] = []
  for message in case.messages {
    match case.codec {
      c if c == codec_json =>
        messages.push(
          @utf8.encode(
            @moonjson.dumps(schema.schema().to_json(request_input, message)),
          ),
        )
      _ => messages.push(message)
    }
  }
  let content : @connect.Content = {
    codec: if case.codec == codec_json {
      Json
    } else {
      Proto
    },
    streaming: case.stream_type != stream_unary,
  }
  let metadata : Array[@header.Header] = []
  for (name, values) in case.headers {
    for value in values {
      metadata.push({
        name: @utf8.encode(name),
        value: @wire.metadata_value_to_wire(
          @utf8.encode(name),
          @utf8.encode(value),
        ),
      })
    }
  }
  if case.request_delay_ms > 0 {
    @async.sleep(case.request_delay_ms)
  }
  let name = compression_name(case.compression)
  let encoding : String? = if name == "identity" { None } else { Some(name) }
  // What the request is compressed with is the case's choice; what the reply may be
  // compressed with is ours. zstd frames from Go's encoder carry an xxhash64 content
  // checksum that moonzip verifies as CRC32, so a zstd *reply* is not one this library can
  // read. Declaring gzip instead is what the protocol's accept list is for: the peer writes
  // a reply this client can decode, and the request still exercises the case's algorithm.
  let accept : Array[String] = if name == "identity" {
    []
  } else if name == "zstd" {
    ["gzip"]
  } else {
    [name]
  }
  // A case that asks for cancellation is driven over an incremental exchange; every other
  // case is one POST. The two paths are different transports, not a flag on one: a one-shot
  // POST has no point at which to cancel before its send side closes.
  let attempt : Result[@connect.Reply?, @connect.Failure] = if case.cancel_present {
    Ok(
      Some(
        run_exchange(case, path, content, messages, metadata, encoding, accept),
      ),
    ) catch {
      @connect.CallFailed(failure) => Err(failure)
      e =>
        Err({
          status: Unknown,
          message: e.to_string(),
          details: [],
          headers: [],
          trailers: [],
          payloads: [],
        })
    }
  } else {
    // A call with a deadline is the caller's to give up on: the header tells the far end what
    // it has left, and a caller that waited only for the far end would wait for a server that
    // is under no obligation to hurry.
    match case.timeout_ms {
      Some(millis) =>
        Ok(
          @async.with_timeout_opt(millis, () => {
            post(case, path, content, messages, metadata, encoding, accept)
          }),
        ) catch {
          @connect.CallFailed(failure) => Err(failure)
          e =>
            Err({
              status: DeadlineExceeded,
              message: e.to_string(),
              details: [],
              headers: [],
              trailers: [],
              payloads: [],
            })
        }
      None =>
        Ok(
          Some(post(case, path, content, messages, metadata, encoding, accept)),
        ) catch {
          @connect.CallFailed(failure) => Err(failure)
          e => raise e
        }
    }
  }
  // `with_timeout_opt` answers `None` when the deadline passed, which is the failure the
  // protocol names for it.
  let outcome : Result[@connect.Reply, @connect.Failure] = match attempt {
    Ok(Some(reply)) => Ok(reply)
    Ok(None) =>
      Err({
        status: DeadlineExceeded,
        message: "",
        details: [],
        headers: [],
        trailers: [],
        payloads: [],
      })
    Err(failure) => Err(failure)
  }
  // Whatever the server sent, in the runner's terms: each message relayed as the payload it
  // carried, and a failure as the protocol's status with what came with it.
  let payloads : Array[Bytes] = []
  let mut in_message_error : Bytes? = None
  let reply_messages = match outcome {
    Ok(reply) => reply.messages
    Err(failure) => failure.payloads
  }
  let limit = case.receive_limit
  for message in reply_messages {
    if limit > 0 && message.length() > limit {
      raise @wire.StatusError(
        ResourceExhausted,
        "a message of " +
        message.length().to_string() +
        " octets exceeded the limit",
      )
    }
    let (payload, error) = split_response(
      case, response_output, message, schema,
    )
    match error {
      Some(error) => in_message_error = Some(error)
      None => payloads.push(payload)
    }
  }
  // Only the answers that arrived before the caller gave up are reported. A case cancelled
  // after a stated number of them keeps exactly that many; every other cancellation keeps
  // whatever the exchange had already read, which is none for a half-duplex call and the
  // per-message answers for a full-duplex one.
  let kept = if case.cancel_kind == 3 &&
    payloads.length() > case.cancel_responses {
    payloads[0:case.cancel_responses].to_owned()
  } else {
    payloads
  }
  let (headers, trailers, failure) = match outcome {
    Ok(reply) => (reply.headers, reply.trailers, in_message_error)
    Err(failure) =>
      (
        failure.headers,
        failure.trailers,
        Some(
          error_bytes(
            @wire.Status::code(failure.status),
            failure.message,
            details=failure.details,
          ),
        ),
      )
  }
  // A call that posted no message and is supposed to answer one has failed the way a handler
  // that answered nothing does.
  if kept.length() == 0 &&
    failure is None &&
    (case.stream_type == stream_unary || case.stream_type == stream_client) {
    raise @wire.StatusError(Internal, "the call answered no message")
  }
  {
    headers: group_headers(headers),
    trailers: group_headers(trailers),
    payloads: kept,
    error: match failure {
      Some(error) => Some(error)
      // Giving up is an outcome of the call, whichever way it happened: the answers that did
      // arrive are kept and the failure is the one the protocol names for it.
      None => if case.cancel_present { Some(error_bytes(1, "")) } else { None }
    },
  }
}

///|
/// Drive one cancellation case over an incremental exchange. The request head goes out first,
/// each message is its own write, and the call ends — or is abandoned — at the point the case
/// names. A cancellation is a real abort of the request in flight, not a driver that stopped
/// reading and then reported a made-up status.
async fn run_exchange(
  case : Case,
  path : String,
  content : @connect.Content,
  messages : Array[Bytes],
  metadata : Array[@header.Header],
  encoding : String?,
  accept : Array[String],
) -> @connect.Reply {
  let tls = tls_client(case)
  let stream : &@connect.StreamTransport = if case.http_version == 2 {
    let transport = match tls {
      Some(tls) => @net.Http2StreamTransport::secure(case.host, case.port, tls)
      None => @net.Http2StreamTransport::new(case.host, case.port)
    }
    (transport : &@connect.StreamTransport)
  } else {
    let transport = match tls {
      Some(tls) => @net.Http1StreamTransport::secure(case.host, case.port, tls)
      None => @net.Http1StreamTransport::new(case.host, case.port)
    }
    (transport : &@connect.StreamTransport)
  }
  let exchange = @connect.Exchange::open(
    stream,
    path,
    content,
    metadata~,
    encoding?,
    accept~,
    timeout_millis?=case.timeout_ms,
  )
  // A full-duplex server answers each request as it reads it, so those answers have arrived
  // before the caller gives up. A half-duplex one waits for the send side to close, and there
  // is nothing to read yet — reading here would block until the cancellation was already due.
  let full_duplex = case.stream_type == stream_full_bidi
  for message in messages {
    exchange.send(message)
    if full_duplex {
      ignore(exchange.next() catch { _ => None })
    }
  }
  match case.cancel_kind {
    // Cancel instead of closing the send side: every request has gone out, but the end-stream
    // envelope never does, and the connection is aborted.
    1 => exchange.cancel()
    // Close the send side, then give up a stated time later. If the call answered first, that
    // answer is the outcome; otherwise the exchange is cancelled while its reply is in flight.
    2 => {
      exchange.close_send()
      let finished = @async.with_timeout_opt(case.cancel_millis, () => {
        exchange.finish()
      }) catch {
        _ => None
      }
      match finished {
        Some(reply) => {
          exchange.close()
          return reply
        }
        None => exchange.cancel()
      }
    }
    // Close the send side, read the stated number of answers, then stop reading and abort.
    3 => {
      exchange.close_send()
      for _ in 0..<case.cancel_responses {
        ignore(exchange.next() catch { _ => None })
      }
      exchange.cancel()
    }
    // A `cancel` message with no timing means cancel as soon as the send side is closed.
    _ => {
      exchange.close_send()
      exchange.cancel()
    }
  }
  // A cancelled exchange answers with CANCELED; anything it read first is in `payloads`, and
  // the driver decides how much of that the case is allowed to report.
  let reply = exchange.finish()
  exchange.close()
  reply
}

///|
/// A message name as the schema keys it: with the leading dot.
fn dotted(name : String) -> String {
  "." + name
}
