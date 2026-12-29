///|
test "grpc-web binary and base64 text frame round-trip" {
  let raw = Buffer()
  raw.write_bytesview(encode_data_frame(b"abc"))
  raw.write_bytesview(encode_trailer_frame([("grpc-status", "0")]))
  let bytes = raw.to_bytes()
  let text_body = encode_body(bytes, WebFormat::TextProto)
  let decoded_raw = decode_body(text_body, WebFormat::TextProto).unwrap()
  let frames = decode_frames(decoded_raw)
  assert_eq(frames.length(), 2)
  assert_eq(frames[0], WebFrame::Data(compressed=false, payload=b"abc"))
  assert_eq(frames[1], WebFrame::Trailer([("grpc-status", "0")]))
}

///|
test "grpc-web server serves unary and rejects bomb payloads" {
  let srv = WebServer::new(max_recv=16)
  srv.handle("/echo.Echo/Say", @stream.Handler::Unary(fn(_ctx, req) { req }))
  let req = encode_request([b"hello"], WebFormat::Proto)
  let (code, _, resp) = srv.serve(
    "/echo.Echo/Say",
    request_headers(WebFormat::Proto),
    req,
  )
  assert_eq(code, 200)
  let reply = decode_reply(resp, WebFormat::Proto)
  assert_eq(reply.status, @wire.Status::Ok)
  assert_eq(reply.messages, [b"hello"])
  // Oversized message rejected with ResourceExhausted.
  let big = encode_request([b"01234567890123456789"], WebFormat::Proto)
  let (_, _, big_resp) = srv.serve(
    "/echo.Echo/Say",
    request_headers(WebFormat::Proto),
    big,
  )
  assert_eq(
    decode_reply(big_resp, WebFormat::Proto).status,
    @wire.Status::ResourceExhausted,
  )
}
