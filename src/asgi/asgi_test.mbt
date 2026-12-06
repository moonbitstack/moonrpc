///|
test "grpc_handler routes unary rpc through moonasgi" {
  let handlers : Map[String, @stream.Handler] = Map::from_array([
    ("/echo.Echo/Say", Unary((_ctx, req) => b"asgi:" + req)),
  ])
  let scope : @asgi_spec.Scope = Http(
    @asgi_spec.HttpScope::new(
      http_method="POST",
      path="/echo.Echo/Say",
      http_version="2",
      headers=[("content-type", "application/grpc")],
    ),
  )
  let out = @moonasgi.run_http(@asgi.grpc_handler(handlers), scope, [
    HttpRequest(body=@wire.encode_message(b"hi"), more_body=false),
  ])
  let _app = @asgi.grpc_to_asgi(handlers)
  assert_eq(out.length() >= 2, true)
  match out[1] {
    HttpResponseBody(body~, ..) => {
      let decoded = @wire.split_messages(body)
      assert_eq(decoded, [b"asgi:hi"])
    }
    _ => fail("expected HttpResponseBody")
  }
}

///|
test "connect_handler serves connect unary request through moonasgi" {
  let srv = @connect.Server::new()
  srv.add("/greet.Greeter/Hello", {
    input: "greet.Req",
    output: "greet.Resp",
    handler: Unary((_ctx, req) => b"hello:" + req),
  })
  let _app = @asgi.connect_to_asgi(srv)
  let scope : @asgi_spec.Scope = Http(
    @asgi_spec.HttpScope::new(http_method="POST", path="/greet.Greeter/Hello", headers=[
      ("content-type", "application/proto"),
    ]),
  )
  let out = @moonasgi.run_http(@asgi.connect_handler(srv), scope, [
    HttpRequest(body=b"world", more_body=false),
  ])
  match out[1] {
    HttpResponseBody(body~, ..) => assert_eq(body, b"hello:world")
    _ => fail("expected HttpResponseBody")
  }
}
