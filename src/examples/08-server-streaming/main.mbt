// Server streaming: one request, an ordered run of replies. The server registers a
// `Count/Up` handler that returns several messages; the client opens the stream, sends
// the single request with END_STREAM, and reassembles every framed reply in order off
// one `CallReply`. All in memory over the two pure engines — no socket.
//
//     moon run src/examples/08-server-streaming

///|
fn drive(
  server : @moonrpc.H2Server,
  client : @moonrpc.H2Client,
  ids : Array[Int32],
  initial : Array[@http2.Frame],
) -> Unit raise {
  let to_server : Array[@http2.Frame] = []
  let to_client : Array[@http2.Frame] = []
  for f in client.preface() {
    to_server.push(f)
  }
  for f in server.preface() {
    to_client.push(f)
  }
  for f in initial {
    to_server.push(f)
  }
  let mut si = 0
  let mut ci = 0
  let mut steps = 0
  while !all_done(client, ids) && steps < 100000 {
    steps = steps + 1
    if si < to_server.length() {
      let f = to_server[si]
      si = si + 1
      for r in server.feed(f) {
        to_client.push(r)
      }
    } else if ci < to_client.length() {
      let f = to_client[ci]
      ci = ci + 1
      for r in client.feed(f) {
        to_server.push(r)
      }
    } else {
      break
    }
  }
}

///|
fn all_done(client : @moonrpc.H2Client, ids : Array[Int32]) -> Bool {
  for id in ids {
    if !client.is_done(id) {
      return false
    }
  }
  true
}

///|
/// A message `{ int32 n = 1 }`.
fn count_msg(n : Int32) -> Bytes {
  let buf = @buffer.Buffer()
  @pbwire.append_tag(buf, 1, Varint)
  @pbwire.append_varint(buf, n.to_int64().reinterpret_as_uint64())
  buf.to_bytes()
}

///|
fn read_int_field(msg : Bytes) -> Int32 {
  try {
    let (_, _, next) = @pbwire.consume_tag(msg[:], at=0, limit=msg.length())
    let (v, _) = @pbwire.consume_varint(msg[:], at=next, limit=msg.length())
    v.reinterpret_as_int64().to_int()
  } catch {
    _ => -1
  }
}

///|
fn run() -> Unit raise {
  let server = @moonrpc.H2Server::new()
  // One request carrying a start value; the reply stream counts up from it.
  server.register_server_streaming("/count.Count/Up", (_ctx, req) => {
    let start = read_int_field(req)
    [count_msg(start), count_msg(start + 1), count_msg(start + 2)]
  })
  let client = @moonrpc.H2Client::new()
  let (id, initial) = client.unary("/count.Count/Up", count_msg(233))
  drive(server, client, [id], initial)
  // Read the reply stream incrementally: `take_messages` drains the buffered replies
  // (clearing them), the counterpart to reading them all at once off `reply`.
  println("has buffered replies: \{client.has_messages(id)}")
  let messages = client.take_messages(id)
  let status = client.reply(id).grpc_status
  println("grpc-status \{status}, \{messages.length()} replies:")
  for m in messages {
    println("  n = \{read_int_field(m)}")
  }
}

///|
#coverage.skip
fn main {
  run() catch {
    e => println("error: \{e}")
  }
}
