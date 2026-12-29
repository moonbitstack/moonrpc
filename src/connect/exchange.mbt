///|
/// The body of a request, compressed when the caller asked for an encoding this client writes.
fn encode_request(encoding : String?, body : Bytes) -> Bytes {
  encode_compression(compression_of(encoding), body)
}

///|
/// The value of the first header named `name`.
pub fn header_of(headers : Array[@header.Header], name : String) -> String? {
  for h in headers {
    if @utf8.decode_lossy(h.name).to_lower() == name {
      return Some(@utf8.decode_lossy(h.value).to_lower())
    }
  }
  None
}

///|
/// A reply body as the caller reads it, decompressed when the reply said it was compressed.
fn decode_reply(
  headers : Array[@header.Header],
  body : Bytes,
) -> Bytes raise CallFailed {
  let name = compression_of(header_of(headers, "content-encoding"))
  if name == "identity" {
    return body
  }
  match decode_compression(name, body) {
    Some(plain) => plain
    None =>
      raise CallFailed({
        status: Internal,
        message: "the reply body would not inflate",
        details: [],
        headers: [],
        trailers: [],
        payloads: [],
      })
  }
}

///|
/// Read a streaming reply body: every envelope, with the end-stream envelope's `metadata`
/// turned back into trailing headers and its `error` into a trailer the caller can see.
fn read_stream(
  body : Bytes,
  encoding : String,
) -> (Array[Bytes], Array[@header.Header]) raise CallFailed {
  let messages : Array[Bytes] = []
  let trailers : Array[@header.Header] = []
  let (envelopes, _at) = split_envelopes(body)
  for envelope in envelopes {
    if envelope.is_end_stream() {
      for trailer in trailers_of_end(envelope, encoding) {
        trailers.push(trailer)
      }
    } else if envelope.is_compressed() {
      match decode_compression(encoding, envelope.payload) {
        Some(bytes) => messages.push(bytes)
        None =>
          raise CallFailed({
            status: Internal,
            message: "a reply message would not inflate",
            details: [],
            headers: [],
            trailers: [],
            payloads: [],
          })
      }
    } else {
      messages.push(envelope.payload)
    }
  }
  (messages, trailers)
}

///|
/// The trailing metadata an end-stream envelope carries, with an `error` object relayed as
/// the protocol's own error header. The end-stream message may itself be compressed, and a
/// `null` error means the call succeeded — only an object is a failure.
fn trailers_of_end(
  envelope : Envelope,
  encoding : String,
) -> Array[@header.Header] {
  let trailers : Array[@header.Header] = []
  let payload = if envelope.is_compressed() {
    match decode_compression(encoding, envelope.payload) {
      Some(plain) => plain
      None => b""
    }
  } else {
    envelope.payload
  }
  let value = @moonjson.loads(
    @utf8.decode_lossy(payload)[:],
    flavor=@moonjson.strict,
  ) catch {
    _ => Json::null()
  }
  match value {
    Object(members) => {
      match members.get("error") {
        Some(error) =>
          match error {
            Object(_) =>
              trailers.push({
                name: b"connect-error",
                value: @utf8.encode(@moonjson.dumps(error)),
              })
            _ => ()
          }
        None => ()
      }
      match members.get("metadata") {
        Some(Object(metadata)) =>
          for name, item in metadata {
            match item {
              String(text) =>
                trailers.push({
                  name: @utf8.encode(name),
                  value: @utf8.encode(text),
                })
              Array(values) =>
                for one in values {
                  match one {
                    String(text) =>
                      trailers.push({
                        name: @utf8.encode(name),
                        value: @utf8.encode(text),
                      })
                    _ => ()
                  }
                }
              _ => ()
            }
          }
        _ => ()
      }
    }
    _ => ()
  }
  trailers
}

///|
/// Turn a stream's envelopes into a reply, or into the failure its end-stream envelope
/// carries. The messages read before that failure are kept: a stream that answered twice and
/// then failed has still answered twice.
fn finish_stream(
  headers : Array[@header.Header],
  messages : Array[Bytes],
  trailers : Array[@header.Header],
) -> Reply raise CallFailed {
  for trailer in trailers {
    if @utf8.decode_lossy(trailer.name).to_lower() == "connect-error" {
      let value = @moonjson.loads(
        @utf8.decode_lossy(trailer.value)[:],
        flavor=@moonjson.strict,
      ) catch {
        _ => Json::null()
      }
      let (status, message) = error_of_json(value)
      raise CallFailed({
        status,
        message,
        details: error_details(value),
        headers: reply_headers(headers),
        trailers: trailers_without_error(trailers),
        payloads: messages,
      })
    }
  }
  {
    messages,
    headers: reply_headers(headers),
    trailers: trailers_without_error(trailers),
  }
}

///|
/// The encoding a reply's messages were compressed with. A unary body names it in
/// `content-encoding`; a run of envelopes names it in `connect-content-encoding`.
fn response_encoding(
  headers : Array[@header.Header],
  streaming : Bool,
) -> String {
  compression_of(
    header_of(
      headers,
      if streaming {
        "connect-content-encoding"
      } else {
        "content-encoding"
      },
    ),
  )
}

///|
/// A unary call: one request message out, one reply message back, or the failure the server
/// answered with.
pub async fn[T : Transport] Client::unary(
  self : Client[T],
  path : String,
  request : Bytes,
  content~ : Content = { codec: Proto, streaming: false, },
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  encoding? : String,
  accept~ : Array[String] = [],
) -> Reply {
  let headers = request_headers(content, metadata, encoding, accept)
  let all = match timeout_millis {
    Some(millis) =>
      append(headers, {
        name: b"connect-timeout-ms",
        value: @utf8.encode(millis.to_string()),
      })
    None => headers
  }
  let (status, raw_headers, body) = self.transport.post(
    path,
    content,
    encode_request(encoding, request),
    all,
  )
  let (headers, trailers) = split_unary_headers(raw_headers)
  if status != 200 {
    raise CallFailed(
      failure_of(status, body, headers, trailers_without_error(trailers)),
    )
  }
  check_response(content, headers, false)
  {
    messages: [decode_reply(headers, body)],
    headers: reply_headers(headers),
    trailers,
  }
}

///|
/// Every reply message of a server-streaming call.
pub async fn[T : Transport] Client::server_stream(
  self : Client[T],
  path : String,
  request : Bytes,
  content~ : Content = { codec: Proto, streaming: true, },
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  encoding? : String,
  accept~ : Array[String] = [],
) -> Reply {
  let headers = request_headers(content, metadata, encoding, accept)
  let all = match timeout_millis {
    Some(millis) =>
      append(headers, {
        name: b"connect-timeout-ms",
        value: @utf8.encode(millis.to_string()),
      })
    None => headers
  }
  let body = Buffer()
  body.write_bytesview(envelope_of(encoding, request))
  body.write_bytesview(end_envelope(content))
  let (status, raw_headers, answer) = self.transport.post(
    path,
    content,
    body.to_bytes(),
    all,
  )
  if status != 200 {
    raise CallFailed(failure_of(status, answer, raw_headers, []))
  }
  let (headers, unary_trailers) = split_unary_headers(raw_headers)
  check_response(content, headers, any_compressed(answer))
  let (messages, trailers) = read_stream(
    answer,
    response_encoding(raw_headers, true),
  )
  finish_stream(
    headers,
    messages,
    if trailers.length() > 0 {
      trailers
    } else {
      unary_trailers
    },
  )
}
