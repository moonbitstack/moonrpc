///|
/// Build a synchronous HTTP handler from a `@connect.Server`.
pub fn connect_handler(
  server : @connect.Server,
) -> (@asgi_http.Request) -> @asgi_http.Response {
  req => {
    let hdrs : Array[@header.Header] = []
    for pair in req.headers {
      hdrs.push({ name: @utf8.encode(pair.0), value: @utf8.encode(pair.1), })
    }
    let path = if req.query_string.length() > 0 {
      req.path + "?" + @utf8.decode_lossy(req.query_string)
    } else {
      req.path
    }
    let resp = server.serve({ path, headers: hdrs, body: req.body, })
    let out_hdrs : Array[(String, String)] = []
    for h in resp.headers {
      out_hdrs.push((@utf8.decode_lossy(h.name), @utf8.decode_lossy(h.value)))
    }
    @asgi_http.Response::new(resp.status, out_hdrs, resp.body)
  }
}

///|
/// Adapt a `@connect.Server` (Connect + gRPC-Web HTTP endpoints) to a
/// `@moonasgi.AsgiApplication` so it runs on `mooncat` (including multi-worker
/// `--workers N`) or mounts inside `moonapi`.
pub fn connect_to_asgi(
  server : @connect.Server,
) -> async (
  @asgi_spec.Scope,
  async () -> @asgi_spec.Event,
  async (@asgi_spec.Event) -> Unit,
) -> Unit {
  @moonasgi.to_asgi(connect_handler(server))
}

///|
/// Build a synchronous HTTP handler from a map of unary/streaming gRPC
/// handlers (`/pkg.Svc/Method`) using 5-byte gRPC length-prefixed framing.
pub fn grpc_handler(
  handlers : Map[String, @stream.Handler],
) -> (@asgi_http.Request) -> @asgi_http.Response {
  req => {
    match handlers.get(req.path) {
      None =>
        @asgi_http.Response::new(
          200,
          [
            ("content-type", "application/grpc"),
            ("grpc-status", "12"),
            ("grpc-message", "unimplemented: " + req.path),
          ],
          b"",
        )
      Some(handler) => {
        let msgs = @wire.split_messages(req.body)
        let metadata : Array[@header.Header] = []
        for pair in req.headers {
          metadata.push({
            name: @utf8.encode(pair.0),
            value: @utf8.encode(pair.1),
          })
        }
        let ctx : @stream.RpcContext = {
          ..@stream.RpcContext::empty(),
          path: req.path,
          metadata,
        }
        let replies : Array[Bytes] = match handler {
          Unary(f) => {
            let input = if msgs.length() > 0 { msgs[0] } else { b"" }
            [f(ctx, input)]
          }
          ServerStreaming(f) => {
            let input = if msgs.length() > 0 { msgs[0] } else { b"" }
            f(ctx, input)
          }
          ClientStreaming(f) => [f(ctx, msgs)]
          Bidi(make) => {
            let b = make(ctx)
            let out : Array[Bytes] = []
            for m in msgs {
              for r in (b.on_message)(m) {
                out.push(r)
              }
            }
            for r in (b.on_end)() {
              out.push(r)
            }
            out
          }
          Pushed(_) => {
            ctx.fail(12, "pushed async handler requires streaming transport")
            []
          }
        }
        match ctx.status_fail {
          Some((code, msg)) =>
            @asgi_http.Response::new(
              200,
              [
                ("content-type", "application/grpc"),
                ("grpc-status", code.to_string()),
                ("grpc-message", msg),
              ],
              b"",
            )
          None => {
            let out_bytes : Array[Byte] = []
            for r in replies {
              for b in @wire.encode_message(r) {
                out_bytes.push(b)
              }
            }
            @asgi_http.Response::new(
              200,
              [("content-type", "application/grpc"), ("grpc-status", "0")],
              Bytes::from_array(out_bytes),
            )
          }
        }
      }
    }
  }
}

///|
/// Adapt a map of gRPC handlers (`/pkg.Svc/Method`) to a
/// `@moonasgi.AsgiApplication`.
pub fn grpc_to_asgi(
  handlers : Map[String, @stream.Handler],
) -> async (
  @asgi_spec.Scope,
  async () -> @asgi_spec.Event,
  async (@asgi_spec.Event) -> Unit,
) -> Unit {
  @moonasgi.to_asgi(grpc_handler(handlers))
}
