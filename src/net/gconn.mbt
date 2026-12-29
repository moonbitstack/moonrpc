///|
/// Register a unary handler `(request) -> reply` (messages without their gRPC
/// length prefix) for a fully-qualified path `/pkg.Service/Method`.
pub fn GrpcServer::register(
  self : GrpcServer,
  path : String,
  handler : (Bytes) -> Bytes,
) -> Unit {
  self.handlers[path] = Unary((_ctx, req) => handler(req))
}

///|
/// Register a unary handler that receives the [`RpcContext`], so it can read request
/// metadata / the deadline and end the call with a non-OK status via `ctx.fail`.
pub fn GrpcServer::register_unary(
  self : GrpcServer,
  path : String,
  handler : (@moonrpc.RpcContext, Bytes) -> Bytes,
) -> Unit {
  self.handlers[path] = Unary(handler)
}

///|
/// Register a server-streaming handler: one request message in, an ordered
/// sequence of reply messages out.
pub fn GrpcServer::register_server_streaming(
  self : GrpcServer,
  path : String,
  handler : (@moonrpc.RpcContext, Bytes) -> Array[Bytes],
) -> Unit {
  self.handlers[path] = ServerStreaming(handler)
}

///|
/// Register a client-streaming handler: every request message is collected, and
/// after the client half-closes the handler returns one reply.
pub fn GrpcServer::register_client_streaming(
  self : GrpcServer,
  path : String,
  handler : (@moonrpc.RpcContext, Array[Bytes]) -> Bytes,
) -> Unit {
  self.handlers[path] = ClientStreaming(handler)
}

///|
/// Register a bidirectional-streaming handler.
pub fn GrpcServer::register_bidi(
  self : GrpcServer,
  path : String,
  factory : (@moonrpc.RpcContext) -> @moonrpc.BidiHandler,
) -> Unit {
  self.handlers[path] = Bidi(factory)
}

///|
/// Register the `grpc.reflection.v1.ServerReflection` service (and its v1alpha
/// alias) so a reflection client such as `grpcurl` can list and describe the
/// services in `refl`'s descriptor database.
pub fn GrpcServer::register_reflection(
  self : GrpcServer,
  refl : @moonrpc.ReflectionService,
) -> Unit {
  self.handlers[@moonrpc.reflection_v1_path] = refl.handler()
  self.handlers[@moonrpc.reflection_v1alpha_path] = refl.handler()
}

///|
/// Build a fresh per-connection engine seeded with this server's handlers.
fn GrpcServer::engine(self : GrpcServer) -> @moonrpc.H2Server {
  let e = @moonrpc.H2Server::new()
  // The engine is pure and has no clock, so `grpc-timeout` deadlines only mean anything
  // once one is handed to it.
  e.set_clock(() => @async.now())
  e.set_encoding(self.encoding)
  e.set_max_message_size(recv=self.max_recv, send=self.max_send)
  match self.stats {
    Some(handler) => e.set_stats_handler(handler)
    None => ()
  }
  match self.keepalive {
    Some(policy) => e.set_keepalive(policy)
    None => ()
  }
  for interceptor in self.interceptors {
    e.add_interceptor(interceptor)
  }
  // The driver runs each call on its own task, so one slow handler cannot hold up the
  // other streams on the connection.
  e.concurrent()
  for path, handler in self.handlers {
    e.register_handler(path, handler)
  }
  e
}

///|
/// The port a gRPC server listens on unless told otherwise.
///
/// gRPC runs on HTTP/2, which shares a TCP listener with HTTP/1.1 and
/// WebSocket, so it takes the family's number rather than gRPC's conventional
/// 50051: one port for every protocol a server speaks.
pub let port : Int32 = 12000

///|
/// The address this server listens on, or `None` before it is listening. With port 0 asked
/// for, this is where the port the system chose comes back from: a listener reports what it
/// actually bound, not the 0 it was given.
///
/// Kept separate from [`GrpcServer::bind`] because the accept loop can end before the port is
/// asked for, and a caller that already has the address holds it itself.
pub fn GrpcServer::addr(self : GrpcServer) -> @socket.Addr? {
  match self.listener {
    Some(l) => Some(l.addr())
    None => None
  }
}

///|
/// Bind the listening socket now and report the address it got, so a caller can reach the
/// server before the accept loop has started — and so a test asked to listen on port 0 learns
/// the port the system picked. Connections queue from the moment this returns, so the caller
/// may connect immediately; `serve` reuses the socket instead of binding a second one.
pub async fn GrpcServer::bind(
  self : GrpcServer,
  host~ : String = "127.0.0.1",
  port~ : Int32 = port,
  tls? : @tls.Server,
) -> @socket.Addr {
  let server = @tcp.listen(host~, port~, tls?)
  self.listener = Some(server)
  server.addr()
}

///|
/// Serve gRPC on `host:port` — h2c, or over TLS when `tls` is given, in which case every
/// accepted connection must have settled on ALPN `h2` — blocking in the accept loop until
/// the running task is cancelled or `graceful_stop` drains the server. Each connection is
/// driven by `drive`; a failure on one connection is isolated and does not stop the server.
///
/// A socket that [`GrpcServer::bind`] already opened is served as it is, on the address that
/// bind reported.
pub async fn GrpcServer::serve(
  self : GrpcServer,
  host~ : String = "127.0.0.1",
  port~ : Int32 = port,
  tls? : @tls.Server,
) -> Unit {
  let server = match self.listener {
    Some(l) => l
    None => @tcp.listen(host~, port~, tls?)
  }
  self.listener = Some(server)
  self.draining = false
  // The listener is closed from this task and nowhere else. Closing a socket that
  // another task is parked in `accept` on does not wake that task — it wedges it,
  // beyond the reach of cancellation — which is why `graceful_stop` knocks on the
  // port instead of reaching in here.
  defer self.shut(server)
  @async.with_task_group(g => {
    for ;; {
      // A connection whose handshake fails — a client offering no protocol we speak, a
      // certificate it will not accept — is a refused peer, not a broken server: the
      // accept loop goes on, or one bad client takes the listener with it.
      let (conn, _addr) = server.accept() catch { _ => continue }
      if self.draining {
        conn.close()
        break
      }
      // A handshake that did not settle on h2 leaves nothing to say in HTTP/2, so the
      // socket is closed rather than spoken to in a version it did not agree to
      // (RFC 9113 §3.2).
      if unnegotiated(conn) {
        conn.close()
        continue
      }
      let engine = self.engine()
      let id = self.next_conn
      self.next_conn = id + 1
      let live = { conn, engine, writes: @async.Mutex::Mutex(), }
      self.live[id] = live
      g.spawn_bg(allow_failure=true, () => {
        defer conn.close()
        defer self.live.remove(id)
        drive(live, () => self.draining) catch {
          _ => ()
        }
      })
    }
  })
}

///|
/// Release the listening socket and forget it. Only `serve` calls this, on its way out.
fn GrpcServer::shut(self : GrpcServer, server : @tcp.Listener) -> Unit {
  server.close()
  self.listener = None
}

///|
/// Stop serving without cutting anyone off: stop accepting new connections, let the
/// calls that are already running finish, and send every connection a GOAWAY naming
/// the last stream it opened, so clients know what was accepted and can reconnect
/// elsewhere. Returns once the last connection is gone, or after `grace`
/// milliseconds — a client that received the GOAWAY and then went quiet without
/// closing cannot be waited on forever. `serve` returns on its own once the accept
/// loop and the last driver are done, so the task running it ends without being
/// cancelled; if the grace period ran out with connections still open, cancelling
/// that task is what releases them.
pub async fn GrpcServer::graceful_stop(
  self : GrpcServer,
  grace~ : Int32 = 10000,
) -> Unit {
  self.draining = true
  // Knock on our own port. The accept loop is parked and only looks at `draining`
  // when a connection arrives, so this is what lets it notice and stop accepting.
  match self.listener {
    Some(l) =>
      try {
        let knock = @socket.Tcp::connect(l.addr())
        knock.close()
      } catch {
        _ => ()
      }
    None => ()
  }
  let deadline = @async.now() + grace.to_int64()
  while self.live.length() > 0 && @async.now() < deadline {
    for live in self.snapshot() {
      if live.engine.active_streams() == 0 {
        send_frames(live, live.engine.goaway(live.engine.highest_stream())) catch {
          _ => ()
        }
      }
    }
    @async.sleep(10)
  }
}

///|
/// The live connections as they stand right now. A shutdown suspends while it writes
/// and sleeps, and a driver that returns in the meantime removes itself, so walking
/// the map directly would be walking it while it changes.
fn GrpcServer::snapshot(self : GrpcServer) -> Array[Live] {
  let out = []
  for _id, l in self.live {
    out.push(l)
  }
  out
}

///|
/// A minimal in-process h2c gRPC client built on the same frame + HPACK codecs:
/// it drives a real unary call over a real TCP socket and returns
/// `(:status, grpc-status, reply message)`. Proves the server end-to-end.
async fn unary_call(
  host : String,
  port : Int32,
  path : Bytes,
  request : Bytes,
) -> (Bytes, Bytes, Bytes) {
  let conn = @socket.Tcp::connect(
    @socket.Addr::parse(host + ":" + port.to_string()),
  )
  // client @http2.preface + our SETTINGS.
  conn.write(@http2.preface)
  conn.write(@http2.Frame::Settings(params=[], ack=false).encode())
  // request HEADERS (HPACK-encoded pseudo-headers) then a single DATA message.
  let enc = @hpack.Encoder::new()
  let block = enc.encode([
    { name: b":method", value: b"POST", },
    { name: b":scheme", value: b"http", },
    { name: b":path", value: path, },
    { name: b":authority", value: b"127.0.0.1", },
    { name: b"content-type", value: b"application/grpc", },
    { name: b"te", value: b"trailers", },
  ])
  conn.write(
    @http2.Frame::Headers(
      stream_id=1,
      fragment=block,
      end_stream=false,
      end_headers=true,
      priority=None,
      padding=0,
    ).encode(),
  )
  conn.write(
    @http2.Frame::Data(
      stream_id=1,
      data=@moonrpc.encode_message(request),
      end_stream=true,
      padding=0,
    ).encode(),
  )
  // read frames until the END_STREAM trailer; collect status, grpc-status, body.
  let dec = @hpack.Decoder::new()
  let mut status = b""
  let mut grpc_status = b""
  let mut body = b""
  let mut done = false
  while !done {
    let frame = read_frame(conn)
    match frame {
      Settings(ack~, ..) =>
        if !ack {
          conn.write(@http2.Frame::Settings(params=[], ack=true).encode())
        }
      Headers(fragment~, end_stream~, ..) => {
        for h in dec.decode(fragment) {
          if h.name == b":status" {
            status = h.value
          }
          if h.name == b"grpc-status" {
            grpc_status = h.value
          }
        }
        if end_stream {
          done = true
        }
      }
      Data(data~, ..) => body = body + data
      _ => ()
    }
  }
  conn.close()
  let message = match @moonrpc.decode_message(body) {
    Some((_, p)) => p
    None => b""
  }
  (status, grpc_status, message)
}
