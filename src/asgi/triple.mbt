// Unified triple-protocol server: serves native gRPC, gRPC-Web, and Connect
// from one `stream.Registrar` service table on a single port/ASGI app.

///|
/// Unified RPC server multiplexing gRPC, gRPC-Web, and Connect over a single
/// registered service map.
pub struct UnifiedServer {
  handlers : Map[String, @stream.Handler]
  connect : @connect.Server
  web : @web.WebServer
}

///|
/// Create an empty `UnifiedServer`.
pub fn UnifiedServer::new(
  connect_server~ : @connect.Server = @connect.Server::new(),
  max_recv~ : Int32 = @wire.max_message_size,
) -> UnifiedServer {
  {
    handlers: {},
    connect: connect_server,
    web: @web.WebServer::new(max_recv~),
  }
}

///|
/// Register a handler across all three protocols simultaneously.
pub fn UnifiedServer::handle(
  self : UnifiedServer,
  path : String,
  handler : @stream.Handler,
) -> Unit {
  self.handlers[path] = handler
  self.web.handle(path, handler)
  self.connect.add(path, { input: "", output: "", handler, })
}

///|
pub impl @stream.Registrar for UnifiedServer with fn register_handler(
  self,
  path,
  handler,
) {
  self.handle(path, handler)
}

///|
/// Detect protocol from request headers and method, then dispatch to gRPC-Web,
/// gRPC, or Connect.
pub fn UnifiedServer::dispatch(
  self : UnifiedServer,
  req : @asgi_http.Request,
) -> @asgi_http.Response {
  let mut ct = ""
  for pair in req.headers {
    if pair.0.to_lower() == "content-type" {
      ct = pair.1.to_lower()
      break
    }
  }
  if ct.has_prefix("application/grpc-web") {
    let hdrs : Array[@header.Header] = []
    for pair in req.headers {
      hdrs.push({ name: @utf8.encode(pair.0), value: @utf8.encode(pair.1), })
    }
    let (status, out_h, body) = self.web.serve(req.path, hdrs, req.body)
    let out_hdrs : Array[(String, String)] = []
    for h in out_h {
      out_hdrs.push(
        (@utf8.decode_lossy(h.name[:]), @utf8.decode_lossy(h.value[:])),
      )
    }
    return @asgi_http.Response::new(status, out_hdrs, body)
  }
  if ct.has_prefix("application/grpc") {
    return grpc_handler(self.handlers)(req)
  }
  connect_handler(self.connect)(req)
}

///|
/// Build a synchronous triple-protocol ASGI handler.
pub fn triple_handler(
  server : UnifiedServer,
) -> (@asgi_http.Request) -> @asgi_http.Response {
  req => server.dispatch(req)
}

///|
/// Adapt a `UnifiedServer` to a single `@moonasgi.AsgiApplication` serving
/// gRPC, gRPC-Web, and Connect on the same port.
pub fn triple_to_asgi(
  server : UnifiedServer,
) -> async (
  @asgi_spec.Scope,
  async () -> @asgi_spec.Event,
  async (@asgi_spec.Event) -> Unit,
) -> Unit {
  @moonasgi.to_asgi(triple_handler(server))
}
