///|
/// The name a type URL ends with: `type.googleapis.com/pkg.Msg` is `pkg.Msg`.
fn last_segment(url : String) -> String {
  let mut cut = 0
  let mut at = 0
  for ch in url {
    if ch == '/' {
      cut = at + 1
    }
    at = at + 1
  }
  url.exact_view(start=cut, end=url.length()).to_owned()
}

///|
/// The call itself, shaped by the stream type.
async fn post(
  case : Case,
  path : String,
  content : @connect.Content,
  messages : Array[Bytes],
  metadata : Array[@header.Header],
  encoding : String?,
  accept : Array[String],
) -> @connect.Reply {
  let timeout = case.timeout_ms
  let tls = tls_client(case)
  if case.http_version == 2 {
    let transport = match tls {
      Some(tls) =>
        @net.Http2Transport::secure(
          case.host,
          case.port,
          use_get=case.use_get,
          tls,
        )
      None =>
        if case.use_get {
          @net.Http2Transport::get(case.host, case.port)
        } else {
          @net.Http2Transport::new(case.host, case.port)
        }
    }
    let client = @connect.Client::new(transport)
    call(
      client, case, path, content, messages, metadata, timeout, encoding, accept,
    )
  } else {
    let transport = match tls {
      Some(tls) =>
        @net.Http1Transport::secure(
          case.host,
          case.port,
          use_get=case.use_get,
          tls,
        )
      None =>
        if case.use_get {
          @net.Http1Transport::get(case.host, case.port)
        } else {
          @net.Http1Transport::new(case.host, case.port)
        }
    }
    let client = @connect.Client::new(transport)
    call(
      client, case, path, content, messages, metadata, timeout, encoding, accept,
    )
  }
}

///|
async fn[T : @connect.Transport] call(
  client : @connect.Client[T],
  case : Case,
  path : String,
  content : @connect.Content,
  messages : Array[Bytes],
  metadata : Array[@header.Header],
  timeout : Int32?,
  encoding : String?,
  accept : Array[String],
) -> @connect.Reply {
  match case.stream_type {
    t if t == stream_unary =>
      client.unary(
        path,
        messages[0],
        content~,
        metadata~,
        timeout_millis?=timeout,
        encoding?,
        accept~,
      )
    t if t == stream_server =>
      client.server_stream(
        path,
        messages[0],
        content~,
        metadata~,
        timeout_millis?=timeout,
        encoding?,
        accept~,
      )
    t if t == stream_client =>
      client.client_stream(
        path,
        messages,
        content~,
        metadata~,
        encoding?,
        accept~,
        timeout_millis?=timeout,
      )
    _ =>
      client.bidi(
        path,
        messages,
        content~,
        metadata~,
        encoding?,
        accept~,
        timeout_millis?=timeout,
      )
  }
}

///|
/// The two things a response message can carry, relayed as the bytes the runner decodes: the
/// `payload` field, and the `error` field a reference service puts a requested failure in.
fn split_response(
  case : Case,
  output_type : String,
  message : Bytes,
  schema : @reference.Service,
) -> (Bytes, Bytes?) raise {
  let body = match case.codec {
    c if c == codec_json => {
      // An empty body is an empty message: the JSON mapping writes one as nothing at all.
      if message.length() == 0 {
        return (b"", None)
      }
      let value = @moonjson.loads(
        @utf8.decode_lossy(message)[:],
        flavor=@moonjson.strict,
      ) catch {
        _ => raise @wire.StatusError(Internal, "the reply is not JSON")
      }
      schema.schema().to_bytes(output_type, value) catch {
        _ =>
          raise @wire.StatusError(
            Internal,
            "the reply does not fit its own schema",
          )
      }
    }
    _ => message
  }
  let reader = @pb.Reader::new(body)
  let mut payload = b""
  let mut error = b""
  while !reader.eof() {
    let (field, wire) = reader.read_tag() catch { _ => break }
    match field {
      1 => payload = reader.read_len_delim() catch { _ => b"" }
      2 => error = reader.read_len_delim() catch { _ => b"" }
      _ => reader.skip(wire) catch { _ => break }
    }
  }
  if error.length() > 0 {
    return (b"", Some(error))
  }
  (payload, None)
}

///|
/// The request type a method of this shape takes, by the name the schema knows it under.
fn request_type(case : Case) -> String {
  let prefix = ".connectrpc.conformance.v1."
  if case.method_name == "Unimplemented" {
    return prefix + "UnimplementedRequest"
  }
  match case.stream_type {
    t if t == stream_client => prefix + "ClientStreamRequest"
    t if t == stream_server => prefix + "ServerStreamRequest"
    t if t == stream_half_bidi || t == stream_full_bidi =>
      prefix + "BidiStreamRequest"
    _ => prefix + "UnaryRequest"
  }
}

///|
fn response_type(case : Case) -> String {
  let prefix = ".connectrpc.conformance.v1."
  if case.method_name == "Unimplemented" {
    return prefix + "UnimplementedResponse"
  }
  match case.stream_type {
    t if t == stream_client => prefix + "ClientStreamResponse"
    t if t == stream_server => prefix + "ServerStreamResponse"
    t if t == stream_half_bidi || t == stream_full_bidi =>
      prefix + "BidiStreamResponse"
    _ => prefix + "UnaryResponse"
  }
}

///|
/// Header pairs grouped by name, in the order each name first appeared: the runner compares a
/// header as one entry carrying every value.
fn group_headers(
  headers : Array[@header.Header],
) -> Array[(String, Array[String])] {
  let names : Array[String] = []
  let values : Array[Array[String]] = []
  for header in headers {
    let name = @utf8.decode_lossy(header.name)
    let value = @utf8.decode_lossy(header.value)
    let mut at = -1
    for i in 0..<names.length() {
      if names[i] == name {
        at = i
        break
      }
    }
    if at < 0 {
      names.push(name)
      values.push([value])
    } else {
      values[at].push(value)
    }
  }
  let out : Array[(String, Array[String])] = []
  for i in 0..<names.length() {
    out.push((names[i], values[i]))
  }
  out
}

// -- the answer -------------------------------------------------------------

///|
/// A `ClientCompatResponse` carrying a result.
fn ok_response(name : String, result : Result_) -> Bytes {
  let body = @pb.Writer::new()
  for (header, values) in result.headers {
    body.message_(1, header_bytes(header, values))
  }
  for payload in result.payloads {
    body.message_(2, payload)
  }
  match result.error {
    Some(error) => body.message_(3, error)
    None => ()
  }
  for (header, values) in result.trailers {
    body.message_(4, header_bytes(header, values))
  }
  let response = @pb.Writer::new()
  response.string_(1, name)
  response.message_(2, body.to_bytes())
  response.to_bytes()
}

///|
/// A `ClientCompatResponse` saying the driver could not run the case at all.
fn client_error(name : String, message : String) -> Bytes {
  let body = @pb.Writer::new()
  body.string_(1, message)
  let response = @pb.Writer::new()
  response.string_(1, name)
  response.message_(3, body.to_bytes())
  response.to_bytes()
}

///|
fn header_bytes(name : String, values : Array[String]) -> Bytes {
  let out = @pb.Writer::new()
  out.string_(1, name)
  for value in values {
    out.string_(2, value)
  }
  out.to_bytes()
}

///|
/// An `Error`: the protocol's status code and its message. The runner compares the code, and
/// the message only where the case names one.
fn error_bytes(
  code : Int32,
  message : String,
  details~ : Array[Bytes] = [],
) -> Bytes {
  let out = @pb.Writer::new()
  out.enum_(1, code)
  if message.length() > 0 {
    out.string_(2, message)
  }
  for detail in details {
    out.message_(3, detail)
  }
  out.to_bytes()
}
