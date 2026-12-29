// Sans-I/O gRPC-Web server: shares the same `stream.Registrar` service table
// as native gRPC and Connect.

///|
/// In-memory gRPC-Web server dispatching requests over HTTP/1.1 or ASGI.
pub struct WebServer {
  handlers : Map[String, @stream.Handler]
  compressors : @wire.CompressorRegistry
  max_recv : Int32
}

///|
/// Create a new gRPC-Web server.
pub fn WebServer::new(
  max_recv~ : Int32 = @wire.max_message_size,
  compressors~ : @wire.CompressorRegistry = @wire.CompressorRegistry::defaults(),
) -> WebServer {
  { handlers: {}, compressors, max_recv, }
}

///|
/// Register a handler directly under its `/package.Service/Method` path.
pub fn WebServer::handle(
  self : WebServer,
  path : String,
  handler : @stream.Handler,
) -> Unit {
  self.handlers[path] = handler
}

///|
/// Whether a handler is registered for `path`.
pub fn WebServer::has_route(self : WebServer, path : String) -> Bool {
  self.handlers.contains(path)
}

///|
pub impl @stream.Registrar for WebServer with fn register_handler(
  self,
  path,
  handler,
) {
  self.handlers[path] = handler
}

///|
/// Dispatch a single gRPC-Web HTTP request and return `(status, headers, body)`.
pub fn WebServer::serve(
  self : WebServer,
  path : String,
  req_headers : Array[@header.Header],
  req_body : Bytes,
) -> (Int32, Array[@header.Header], Bytes) {
  let ct = header_value(req_headers, b"content-type").unwrap_or(
    "application/grpc-web+proto",
  )
  let format = WebFormat::of_content_type(ct).unwrap_or(Proto)
  guard self.handlers.get(path) is Some(handler) else {
    return error_response(
      format,
      @wire.Status::Unimplemented,
      "unknown service method: " + path,
    )
  }
  let enc = header_value(req_headers, b"grpc-encoding").unwrap_or("identity")
  guard self.compressors.get(enc) is Some(_) else {
    return error_response(
      format,
      @wire.Status::Unimplemented,
      "unsupported grpc-encoding: " + enc,
    )
  }
  guard decode_body(req_body, format) is Some(raw) else {
    return error_response(
      format,
      @wire.Status::InvalidArgument,
      "invalid grpc-web base64 body",
    )
  }
  let frames = decode_frames(raw)
  let msgs : Array[Bytes] = []
  for f in frames {
    match f {
      Data(compressed~, payload~) =>
        if compressed {
          match
            self.compressors.decompress(enc, payload[:], limit=self.max_recv) {
            Some(plain) => msgs.push(plain)
            None =>
              return error_response(
                format,
                @wire.Status::ResourceExhausted,
                "decompression failed or exceeded max_recv",
              )
          }
        } else if payload.length() > self.max_recv {
          return error_response(
            format,
            @wire.Status::ResourceExhausted,
            "message exceeded max_recv",
          )
        } else {
          msgs.push(payload)
        }
      Trailer(_) => ()
    }
  }
  let meta : Array[@header.Header] = []
  for h in req_headers {
    let name = @utf8.decode_lossy(h.name[:]).to_lower()
    if name != "content-type" && name != "content-length" && name != "host" {
      meta.push({ name: @utf8.encode(name), value: h.value, })
    }
  }
  let deadline = header_value(req_headers, b"grpc-timeout").bind(v => {
    Some(@stream.parse_grpc_timeout(@utf8.encode(v))) catch {
      _ => None
    }
  })
  let ctx : @stream.RpcContext = {
    path,
    metadata: meta,
    deadline_millis: deadline,
    resp_headers: [],
    resp_trailers: [],
    status_fail: None,
    error_details: [],
    di_scope: None,
    cancel: @stream.CancelToken::new(),
  }
  let replies : Array[Bytes] = []
  match handler {
    Unary(f) => {
      let req = if msgs.length() > 0 { msgs[0] } else { b"" }
      replies.push(f(ctx, req))
    }
    ServerStreaming(f) => {
      let req = if msgs.length() > 0 { msgs[0] } else { b"" }
      for r in f(ctx, req) {
        replies.push(r)
      }
    }
    ClientStreaming(f) => replies.push(f(ctx, msgs))
    Bidi(f) => {
      let b = f(ctx)
      for m in msgs {
        for r in (b.on_message)(m) {
          replies.push(r)
        }
      }
      for r in (b.on_end)() {
        replies.push(r)
      }
    }
    Pushed(_) =>
      ctx.fail(12, "pushed async handler requires streaming transport")
  }
  let out = Buffer()
  let (code, msg) = match ctx.status_fail {
    Some((c, m)) => (c, m)
    None => {
      for r in replies {
        out.write_bytesview(encode_data_frame(r))
      }
      (@wire.Status::Ok.code(), "")
    }
  }
  let trailers : Array[(String, String)] = [("grpc-status", code.to_string())]
  if msg.length() > 0 {
    trailers.push(("grpc-message", msg))
  }
  for t in ctx.resp_trailers {
    trailers.push(
      (@utf8.decode_lossy(t.name[:]), @utf8.decode_lossy(t.value[:])),
    )
  }
  if ctx.error_details.length() > 0 {
    let sb = Buffer()
    write_status_details_proto(sb, code, msg, ctx.error_details)
    trailers.push(("grpc-status-details-bin", @base64.encode(sb.to_bytes()[:])))
  }
  out.write_bytesview(encode_trailer_frame(trailers))
  let resp_headers : Array[@header.Header] = [
    { name: b"content-type", value: @utf8.encode(format.content_type()), },
  ]
  for h in ctx.resp_headers {
    resp_headers.push(h)
  }
  (200, resp_headers, encode_body(out.to_bytes(), format))
}

///|
fn error_response(
  format : WebFormat,
  status : @wire.Status,
  msg : String,
) -> (Int32, Array[@header.Header], Bytes) {
  let trailers : Array[(String, String)] = [
    ("grpc-status", status.code().to_string()),
    ("grpc-message", msg),
  ]
  let body = encode_body(encode_trailer_frame(trailers), format)
  let headers : Array[@header.Header] = [
    { name: b"content-type", value: @utf8.encode(format.content_type()), },
  ]
  (200, headers, body)
}

///|
fn header_value(headers : Array[@header.Header], name : Bytes) -> String? {
  for h in headers {
    if h.name == name ||
      @utf8.decode_lossy(h.name[:]).to_lower() ==
      @utf8.decode_lossy(name[:]).to_lower() {
      return Some(@utf8.decode_lossy(h.value[:]))
    }
  }
  None
}

///|
fn write_varint(buf : Buffer, v : Int64) -> Unit {
  let mut x = v.reinterpret_as_uint64()
  while x >= 0x80UL {
    buf.write_byte(((x & 0x7fUL) | 0x80UL).to_byte())
    x = x >> 7
  }
  buf.write_byte(x.to_byte())
}

///|
fn write_status_details_proto(
  buf : Buffer,
  code : Int32,
  message : String,
  details : Array[Bytes],
) -> Unit {
  if code != 0 {
    write_varint(buf, 8L)
    write_varint(buf, code.to_int64())
  }
  if message.length() > 0 {
    let mb = @utf8.encode(message)
    write_varint(buf, 18L)
    write_varint(buf, mb.length().to_int64())
    buf.write_bytesview(mb)
  }
  for d in details {
    write_varint(buf, 26L)
    write_varint(buf, d.length().to_int64())
    buf.write_bytesview(d)
  }
}
