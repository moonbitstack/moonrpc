///|
/// Graceful shutdown over a real socket: a call that is already running is served to
/// completion, the connection then gets its GOAWAY, `serve` returns on its own, and
/// the port stops accept

///|
/// Graceful shutdown over a real socket: the call already running is served to
/// completion, the connection then gets its GOAWAY and closes, `serve` returns on
/// its own, and the port stops accepting.
async test "graceful_stop drains in-flight calls and releases the port" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register("/echo.Echo/Say", req => b"echo:" + req)
    let mut served = false
    let port_18077 = server.bind(port=0).port()
    let task = g.spawn(() => {
      server.serve()
      served = true
    })
    let (status, grpc_status, reply) = unary_call(
      "127.0.0.1", port_18077, b"/echo.Echo/Say", b"qwq",
    )
    assert_eq(status == b"200", true)
    assert_eq(grpc_status == b"0", true)
    assert_eq(reply == b"echo:qwq", true)
    server.graceful_stop(grace=3000)
    @async.sleep(200)
    // The accept loop unwound by itself rather than being cancelled.
    assert_eq(served, true)
    assert_eq(server.live.length(), 0)
    task.cancel()
  })
}

///|
/// A call that is still open when the drain starts is served to completion rather
/// than cut off: the stream is opened, `graceful_stop` runs while it is in flight,
/// and only then does the request body arrive. The reply still comes back OK.
async test "graceful_stop lets a call that is already open finish" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register("/echo.Echo/Say", req => b"echo:" + req)
    let port_18079 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    let conn = @socket.Tcp::connect(
      @socket.Addr::parse("127.0.0.1:" + port_18079.to_string()),
    )
    conn.write(@http2.preface)
    conn.write(@http2.Frame::Settings(params=[], ack=false).encode())
    let enc = @hpack.Encoder::new()
    let block = enc.encode([
      { name: b":method", value: b"POST", },
      { name: b":scheme", value: b"http", },
      { name: b":path", value: b"/echo.Echo/Say", },
      { name: b"content-type", value: b"application/grpc", },
      { name: b"te", value: b"trailers", },
    ])
    // HEADERS without END_STREAM: the stream is open and the server is waiting on us.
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
    @async.sleep(200)
    let drain = g.spawn(() => server.graceful_stop(grace=5000))
    @async.sleep(200)
    // Now finish the request. A server that cut the call off at the drain would have
    // closed this socket already.
    conn.write(
      @http2.Frame::Data(
        stream_id=1,
        data=@moonrpc.encode_message(b"hhh"),
        end_stream=true,
        padding=0,
      ).encode(),
    )
    let dec = @hpack.Decoder::new()
    let mut grpc_status = b""
    let mut body = b""
    let mut done = false
    while !done {
      let frame = read_frame(conn)
      match frame {
        Headers(fragment~, end_stream~, ..) => {
          for h in dec.decode(fragment) {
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
    assert_eq(grpc_status == b"0", true)
    let message = match @moonrpc.decode_message(body) {
      Some((_, p)) => p
      None => b""
    }
    assert_eq(message == b"echo:hhh", true)
    conn.close()
    drain.wait()
    task.cancel()
  })
}

///|
/// Open a call carrying `timeout` as its `grpc-timeout`, let `delay` milliseconds of
/// real time pass before finishing the request, and return the `grpc-status` the server
/// answered with. The time is spent by the client, not by a handler: handlers are
/// synchronous, so the only way to spend real time inside a call is to be slow sending
/// it — which is also the shape of the deadline a real client hits.
async fn timed_call(port : Int32, timeout : Bytes, delay : Int32) -> Bytes {
  let conn = @socket.Tcp::connect(
    @socket.Addr::parse("127.0.0.1:" + port.to_string()),
  )
  conn.write(@http2.preface)
  conn.write(@http2.Frame::Settings(params=[], ack=false).encode())
  let enc = @hpack.Encoder::new()
  let block = enc.encode([
    { name: b":method", value: b"POST", },
    { name: b":scheme", value: b"http", },
    { name: b":path", value: b"/slow.S/Wait", },
    { name: b":authority", value: b"127.0.0.1", },
    { name: b"content-type", value: b"application/grpc", },
    { name: b"te", value: b"trailers", },
    { name: b"grpc-timeout", value: timeout, },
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
  @async.sleep(delay)
  conn.write(
    @http2.Frame::Data(
      stream_id=1,
      data=@moonrpc.encode_message(b"qwq"),
      end_stream=true,
      padding=0,
    ).encode(),
  )
  let dec = @hpack.Decoder::new()
  let mut grpc_status = b""
  let mut done = false
  while !done {
    match read_frame(conn) {
      Settings(ack~, ..) =>
        if !ack {
          conn.write(@http2.Frame::Settings(params=[], ack=true).encode())
        }
      Headers(fragment~, end_stream~, ..) => {
        for h in dec.decode(fragment) {
          if h.name == b"grpc-status" {
            grpc_status = h.value
          }
        }
        if end_stream {
          done = true
        }
      }
      _ => ()
    }
  }
  conn.close()
  grpc_status
}

///|
async test "a call whose deadline passes on the wire is answered DEADLINE_EXCEEDED" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register("/slow.S/Wait", req => req)
    let port_18078 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    // 50 ms of deadline, and 250 ms before the request finishes arriving: the engine
    // reads the driver's clock, so the call is over before the handler could run.
    assert_eq(timed_call(port_18078, b"50m", 250) == b"4", true)
    // The same call inside its deadline is served as usual.
    assert_eq(timed_call(port_18078, b"10S", 0) == b"0", true)
    task.cancel()
  })
}

///|
async test "a call left waiting past its deadline is cut off when the connection next speaks" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register_client_streaming("/slow.S/Collect", (_ctx, _msgs) => b"done")
    let port_18080 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    let conn = @socket.Tcp::connect(
      @socket.Addr::parse("127.0.0.1:" + port_18080.to_string()),
    )
    conn.write(@http2.preface)
    conn.write(@http2.Frame::Settings(params=[], ack=false).encode())
    let enc = @hpack.Encoder::new()
    let block = enc.encode([
      { name: b":method", value: b"POST", },
      { name: b":scheme", value: b"http", },
      { name: b":path", value: b"/slow.S/Collect", },
      { name: b":authority", value: b"127.0.0.1", },
      { name: b"content-type", value: b"application/grpc", },
      { name: b"te", value: b"trailers", },
      { name: b"grpc-timeout", value: b"50m", },
    ])
    // Open the call and then go quiet: nothing else will ever arrive for this stream.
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
    @async.sleep(250)
    // Two PINGs the call has nothing to do with. The driver takes each one as its cue to
    // look at the clock, so the expired call is cut off between the two answers.
    conn.write(@http2.Frame::Ping(payload=b"heke1228", ack=false).encode())
    conn.write(@http2.Frame::Ping(payload=b"lfanke00", ack=false).encode())
    let dec = @hpack.Decoder::new()
    let mut grpc_status = b""
    let mut acks = 0
    while acks < 2 {
      match read_frame(conn) {
        Ping(ack~, ..) => if ack { acks = acks + 1 }
        Settings(ack~, ..) =>
          if !ack {
            conn.write(@http2.Frame::Settings(params=[], ack=true).encode())
          }
        Headers(fragment~, ..) =>
          for h in dec.decode(fragment) {
            if h.name == b"grpc-status" {
              grpc_status = h.value
            }
          }
        _ => ()
      }
    }
    assert_eq(grpc_status == b"4", true)
    conn.close()
    task.cancel()
  })
}
