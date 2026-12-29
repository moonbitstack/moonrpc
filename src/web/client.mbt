// Sans-I/O gRPC-Web client helper & Caller adapter.

///|
/// A decoded gRPC-Web call response containing frames and parsed trailer metadata.
pub(all) struct WebReply {
  messages : Array[Bytes]
  trailers : Array[(String, String)]
  status : @wire.Status
  message : String
}

///|
/// Decode a complete gRPC-Web HTTP response body into a structured `WebReply`.
pub fn decode_reply(body : Bytes, format : WebFormat) -> WebReply {
  guard decode_body(body, format) is Some(raw) else {
    return {
      messages: [],
      trailers: [],
      status: @wire.Status::Internal,
      message: "invalid grpc-web base64 response",
    }
  }
  let frames = decode_frames(raw)
  let messages : Array[Bytes] = []
  let trailers : Array[(String, String)] = []
  let mut code = 0
  let mut msg = ""
  for f in frames {
    match f {
      Data(payload~, ..) => messages.push(payload)
      Trailer(ts) =>
        for kv in ts {
          trailers.push(kv)
          if kv.0 == "grpc-status" {
            code = @string.parse_int(kv.1) catch { _ => 2 }
          } else if kv.0 == "grpc-message" {
            msg = kv.1
          }
        }
    }
  }
  { messages, trailers, status: @wire.Status::of(code), message: msg, }
}

///|
/// Encode a unary or streaming gRPC-Web request body.
pub fn encode_request(messages : Array[Bytes], format : WebFormat) -> Bytes {
  let buf = Buffer()
  for m in messages {
    buf.write_bytesview(encode_data_frame(m))
  }
  encode_body(buf.to_bytes(), format)
}

///|
/// Build standard gRPC-Web request headers.
pub fn request_headers(
  format : WebFormat,
  extra~ : Array[@header.Header] = [],
) -> Array[@header.Header] {
  let out : Array[@header.Header] = [
    { name: b"content-type", value: @utf8.encode(format.content_type()), },
    { name: b"x-grpc-web", value: b"1", },
  ]
  for h in extra {
    out.push(h)
  }
  out
}

///|
/// Convert a `WebReply` to a `@client.CallReply`.
pub fn WebReply::to_call_reply(self : WebReply) -> @client.CallReply {
  let trailers : Array[@header.Header] = []
  for kv in self.trailers {
    trailers.push({ name: @utf8.encode(kv.0), value: @utf8.encode(kv.1), })
  }
  {
    status: b"200",
    grpc_status: self.status.code(),
    grpc_message: self.message,
    headers: [],
    messages: self.messages,
    trailers,
    committed: true,
    unprocessed: false,
  }
}

///|
/// Pure in-process `Caller` backed by a `WebServer`.
pub struct LocalWebCaller {
  server : WebServer
  format : WebFormat
}

///|
pub fn LocalWebCaller::new(
  server : WebServer,
  format~ : WebFormat = Proto,
) -> LocalWebCaller {
  { server, format, }
}

///|
pub impl @client.Caller for LocalWebCaller with fn invoke(
  self,
  path,
  requests,
  metadata,
  timeout_ms,
  _retry,
) {
  let extra : Array[@header.Header] = []
  for h in metadata {
    extra.push(h)
  }
  if timeout_ms is Some(ms) {
    extra.push({
      name: b"grpc-timeout",
      value: @utf8.encode(@wire.format_timeout_ms(ms.to_int64())),
    })
  }
  let headers = request_headers(self.format, extra~)
  let body = encode_request(requests, self.format)
  let (_, _, resp_body) = self.server.serve(path, headers, body)
  decode_reply(resp_body, self.format).to_call_reply()
}
