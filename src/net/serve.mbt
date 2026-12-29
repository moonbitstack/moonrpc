// The native HTTP/2 socket driver: it pumps bytes between a real connection and the pure
// `@moonrpc.H2Server` engine. All protocol logic lives in the engine; this file only reads
// whole frames off the socket, feeds them in, and writes the engine's replies back. The
// connection is `@tcp.Conn`, which reads and writes the same whether TLS sits under it or
// not. Built for native and wasm via `moonbitlang/async/socket` (`+native+wasm` in
// `supported_targets`).

///|
/// Read exactly one HTTP/2 frame off a byte reader — the 9-octet header, then its
/// declared payload — and decode it with the pure frame codec. Raises when the
/// peer closes mid-frame (a short read) or the bytes are malformed.
async fn read_frame(conn : &@io.Reader) -> @http2.Frame {
  read_payload(conn, conn.read_exactly(9))
}

///|
/// Read one frame, refusing one over the size this endpoint advertised: `None` is a frame
/// too large to be one of ours, told from the nine-octet header alone so the payload is
/// never read. RFC 9113 §4.2 makes that a FRAME_SIZE_ERROR, and checking it here is what
/// stops a peer from making the server buffer an arbitrarily large frame first.
async fn read_frame_sized(conn : &@io.Reader) -> @http2.Frame? {
  let head = conn.read_exactly(9)
  let hdr = @http2.FrameHeader::decode(head)
  if hdr.length > @wire.default_max_frame_size {
    return None
  }
  Some(read_payload(conn, head))
}

///|
/// The rest of a frame whose 9-octet header is already read.
async fn read_payload(conn : &@io.Reader, head : Bytes) -> @http2.Frame {
  let hdr = @http2.FrameHeader::decode(head)
  let payload = if hdr.length > 0 { conn.read_exactly(hdr.length) } else { b"" }
  let buf = @buffer.Buffer()
  buf.write_bytesview(head[:])
  buf.write_bytesview(payload[:])
  let (frame, _) = @http2.decode(buf.to_bytes())
  frame
}

///|
/// Write each frame's exact wire bytes to the socket.
async fn write_frames(conn : &@io.Writer, frames : Array[@http2.Frame]) -> Unit {
  for f in frames {
    conn.write(f.encode())
  }
}

///|
/// One connection as the server holds it: the socket, the engine that owns its protocol
/// state, and the lock that serializes writes, so a call answered on its own task and a
/// shutdown GOAWAY never interleave their bytes.
struct Live {
  conn : @tcp.Conn
  engine : @moonrpc.H2Server
  writes : @async.Mutex
}

///|
/// Write frames to the connection under the connection's write lock. Every writer goes
/// through here: the reader's answers, a call running on its own task, a shutdown.
async fn send_frames(live : Live, frames : Array[@http2.Frame]) -> Unit {
  if frames.length() == 0 {
    return
  }
  live.writes.acquire()
  defer live.writes.release()
  write_frames(live.conn, frames)
}

///|
/// How often the driver looks at the clock while nothing is arriving: a call whose
/// deadline passes in a quiet connection is ended within this long.
let tick_millis : Int32 = 10

///|
/// Run one call the engine handed over, on a task of its own, so a slow handler holds up
/// nothing else on the connection. The handler answers through the responder, which comes
/// back into the engine as `push` and `end`; a handler that raises ends the call with
/// `INTERNAL` rather than leaving the stream open.
async fn run_call(live : Live, call : @moonrpc.Call) -> Unit {
  let responder : @moonrpc.Responder = {
    send: messages => send_frames(live, live.engine.push(call.id, messages)),
    finish: () => send_frames(live, live.engine.end(call.id)),
  }
  (call.run)(call.ctx, call.requests, responder) catch {
    _ => {
      call.ctx.fail(@wire.Status::code(Internal), "handler failed")
      ()
    }
  }
  // A handler that returned without finishing still ends its call: a stream left open
  // with no task behind it would hang the caller for ever.
  send_frames(live, live.engine.end(call.id)) catch {
    _ => ()
  }
}

///|
/// Drive one accepted connection to completion: validate the client connection
/// @http2.preface, send the server SETTINGS, then loop — read a frame, feed it to the
/// engine, write back whatever the engine produces — until the peer closes the connection,
/// a GOAWAY is seen, the engine reports a connection error, or the server is shutting down
/// and this connection has finished its last call.
///
/// Calls are not run inside `feed`: the engine queues them and this loop starts a task for
/// each, while a timer task watches the clock so a deadline passes even on a connection
/// that has gone quiet. Both write through the connection's lock, which is why the engine
/// is only ever stepped from one of them at a time.
async fn drive(live : Live, draining : () -> Bool) -> Unit {
  let engine = live.engine
  let got = live.conn.read_exactly(@http2.preface.length())
  if !@http2.has_preface(got) {
    return
  }
  send_frames(live, engine.preface())
  @async.with_task_group(g => {
    // The calls running on this connection, so a deadline or a reset can stop them.
    let tasks : Map[Int32, @async.Task[Unit]] = Map([])
    let stop = (ids : Array[Int32]) => {
      for id in ids {
        match tasks.get(id) {
          Some(task) => {
            tasks.remove(id)
            task.cancel()
          }
          None => ()
        }
      }
    }
    let ticker = g.spawn(allow_failure=true, () => {
      for ;; {
        @async.sleep(tick_millis)
        if engine.closing() || engine.goaway_received() {
          return
        }
        // A call that ran out of time is ended here, and its task stopped with it.
        send_frames(live, engine.tick()) catch {
          _ => return
        }
        stop(engine.ended_streams())
      }
    })
    let mut leaving = false
    while !leaving {
      let frame = read_frame_sized(live.conn) catch { _ => break }
      let frame = match frame {
        Some(frame) => frame
        None => {
          // Over the size we advertised: the connection ends with the reason on the wire,
          // and the frame itself is never buffered.
          send_frames(
            live,
            engine.fail(
              @http2.error_frame_size_error, "frame over SETTINGS_MAX_FRAME_SIZE",
            ),
          ) catch {
            _ => ()
          }
          break
        }
      }
      // Whatever the engine hands back goes out first, RST_STREAM and GOAWAY included:
      // a connection error is only closed *after* the peer has been told why
      // (RFC 9113 §5.4.1).
      send_frames(live, engine.feed(frame)) catch {
        _ => break
      }
      for call in engine.take_calls() {
        tasks[call.id] = g.spawn(allow_failure=true, () => {
          run_call(live, call)
          tasks.remove(call.id)
        })
      }
      stop(engine.ended_streams())
      if engine.closing() || engine.goaway_received() {
        leaving = true
      } else if draining() && engine.active_streams() == 0 {
        send_frames(live, engine.goaway(engine.highest_stream())) catch {
          _ => ()
        }
        leaving = true
      }
    }
    // The connection is over: the clock reader stops, and so does every call still
    // running on it — a handler waiting on something of its own would otherwise hold the
    // connection's task group open for ever.
    ticker.cancel()
    for _id, task in tasks {
      task.cancel()
    }
  })
}

///|
/// A gRPC server: a registry of handlers keyed by `/pkg.Service/Method` path,
/// served over the self-built HTTP/2 transport — h2c, or TLS with ALPN `h2`. Handlers
/// may be any of the four gRPC call kinds. Each accepted connection gets its own
/// `@moonrpc.H2Server` engine (HPACK and flow control are per-connection state).
pub(all) struct GrpcServer {
  handlers : Map[String, @moonrpc.Handler]
  // The connections being served right now, keyed by a serial number, so that a shutdown
  // can reach them. A connection removes itself when its driver returns; the engine
  // comes along because a shutdown has to ask whether the connection is between calls
  // before it interrupts.
  live : Map[Int32, Live]
  mut listener : @tcp.Listener?
  mut draining : Bool
  mut next_conn : Int32
  // What replies are compressed with, when the caller accepts it. Identity unless a
  // server opts in, so a program that does not care pays nothing for compression.
  mut encoding : @moonrpc.Encoding
  // The interceptor chain every connection's engine is built with, and the two limits a
  // server sets once and applies to each.
  interceptors : Array[@server.Interceptor]
  mut max_recv : Int32
  mut max_send : Int32
  mut keepalive : @wire.ServerKeepalive?
  // Where every connection's engine reports its calls.
  mut stats : @wire.StatsHandler?
}

///|
/// A gRPC server with no registered methods.
pub fn GrpcServer::new() -> GrpcServer {
  {
    handlers: Map([]),
    live: Map([]),
    listener: None,
    draining: false,
    next_conn: 0,
    encoding: @moonrpc.Encoding::Identity,
    interceptors: [],
    max_recv: @wire.max_message_size,
    max_send: @wire.max_message_size,
    keepalive: None,
    stats: None,
  }
}

///|
/// Add a server interceptor: every call on every connection this server accepts runs
/// through it, whichever of the four call kinds it is.
pub fn GrpcServer::add_interceptor(
  self : GrpcServer,
  interceptor : @server.Interceptor,
) -> Unit {
  self.interceptors.push(interceptor)
}

///|
/// Cap the messages this server accepts and sends, in octets, on every connection.
pub fn GrpcServer::set_max_message_size(
  self : GrpcServer,
  recv~ : Int32 = @wire.max_message_size,
  send~ : Int32 = @wire.max_message_size,
) -> Unit {
  self.max_recv = recv
  self.max_send = send
}

///|
/// Hold every peer to a keepalive policy: PINGs closer together than it allows are strikes,
/// and a peer that runs out of them is answered `GOAWAY(ENHANCE_YOUR_CALM)`.
pub fn GrpcServer::set_keepalive(
  self : GrpcServer,
  policy : @wire.ServerKeepalive,
) -> Unit {
  self.keepalive = Some(policy)
}

///|
/// Compress replies with `encoding` whenever the caller's `grpc-accept-encoding` lists it;
/// a caller that did not ask for it still gets identity.
pub fn GrpcServer::set_encoding(
  self : GrpcServer,
  encoding : @moonrpc.Encoding,
) -> Unit {
  self.encoding = encoding
}

///|
/// Report every call on every connection to `handler`, as grpc-go's stats handler does.
pub fn GrpcServer::set_stats_handler(
  self : GrpcServer,
  handler : @wire.StatsHandler,
) -> Unit {
  self.stats = Some(handler)
}

///|
/// Register `handler` at `path`, whichever of the four call shapes it is.
pub fn GrpcServer::register_handler(
  self : GrpcServer,
  path : String,
  handler : @moonrpc.Handler,
) -> Unit {
  self.handlers[path] = handler
}

///|
pub impl @moonrpc.Registrar for GrpcServer with fn register_handler(
  self,
  path,
  handler,
) {
  self.handlers[path] = handler
}
