///|
test "triple_handler dispatches grpc and grpc-web from one registration" {
  let u = UnifiedServer::new()
  u.handle("/svc.Echo/Ping", @stream.Handler::Unary(fn(_ctx, req) { req }))
  let h = triple_handler(u)
  // Native gRPC framing
  let g_req : @asgi_http.Request = {
    http_method: "POST",
    path: "/svc.Echo/Ping",
    query_string: b"",
    headers: [("content-type", "application/grpc")],
    body: @wire.encode_message(b"ping"),
  }
  let g_resp = h(g_req)
  assert_eq(g_resp.status, 200)
  assert_eq(@wire.split_messages(g_resp.body), [b"ping"])
  // gRPC-Web framing
  let w_req : @asgi_http.Request = {
    http_method: "POST",
    path: "/svc.Echo/Ping",
    query_string: b"",
    headers: [("content-type", "application/grpc-web+proto")],
    body: @web.encode_request([b"pong"], @web.WebFormat::Proto),
  }
  let w_resp = h(w_req)
  assert_eq(w_resp.status, 200)
  let decoded = @web.decode_reply(w_resp.body, @web.WebFormat::Proto)
  assert_eq(decoded.status, @wire.Status::Ok)
  assert_eq(decoded.messages, [b"pong"])
}
