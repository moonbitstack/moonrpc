// The rest of Apache Thrift's transports. `TFramedTransport` puts a length in front of every
// message, which is what `thrift.mbt` drives; the others do not, and each has its own way of
// saying where one message ends:
//
// - `TBufferedTransport` and the unframed one put nothing between messages, so a reader parses
//   the message it has and asks for more until it has one whole;
// - `TZlibTransport` is one zlib stream in each direction, synchronising-flushed at every
//   message, so the receiver decodes what has arrived and parses that;
// - `THttpClient` is one POST per call, the message as the body, so the message is the body.
//
// The three that need the end of a message find it with `@thrift.message_len`, which is the
// one place that knowledge lives.

///|
/// The transport a Thrift call travels in. The four are Apache Thrift's; the protocol inside is
/// independent of all of them.
pub(all) enum ThriftWire {
  /// TFramedTransport: a four-octet big-endian length in front of every message.
  Framed
  /// TBufferedTransport and its unbuffered twin: nothing between messages.
  Buffered
  /// TZlibTransport: a zlib stream over the socket, flushed at every message boundary.
  Zlib
  /// THttpClient: one POST per call, the message as the body.
  Http
}

///|
/// The writing half of the zlib transport: a DEFLATE stream behind the two header octets the
/// zlib container asks for, with a synchronising flush at every message so the peer can read
/// one before the connection ends.
pub struct ZlibOut {
  inner : @deflate.Writer
  mut header : Bytes
}

///|
/// A compressor at the level zlib's own default names, which is what the reference
/// implementations open with.
pub fn ZlibOut::new() -> ZlibOut {
  // The container's header is the two octets `zlib` writes for this level and window; taking
  // them from there rather than computing them keeps one statement of RFC 1950 §2.2.
  let empty = @zlib.zlib(b"", level=6)
  { inner: @deflate.Writer::new(level=6), header: empty[0:2].to_owned(), }
}

///|
/// One message, compressed: the header the first time, the block, and the flush that lets the
/// peer read it now.
pub fn ZlibOut::write(
  self : ZlibOut,
  body : Bytes,
) -> Bytes raise @thrift.ThriftError {
  let out = @buffer.Buffer()
  out.write_bytesview(self.header)
  self.header = b""
  try {
    out.write_bytesview(self.inner.push(body[:]))
    out.write_bytesview(self.inner.flush())
  } catch {
    _ => raise @thrift.Malformed("the zlib stream would not deflate")
  }
  out.to_bytes()
}

///|
/// The reading half of the zlib transport: one DEFLATE stream, whose messages end where the
/// sender synchronising-flushed.
///
/// A synchronising flush is an empty stored block, and its four octets `00 00 ff ff` are the
/// only thing in a DEFLATE stream that says "a message ends here". The stream is not
/// self-describing in any other way, and a reader has to be handed a whole message at a time:
/// the decoder this library uses, asked to decode a block that is not all there, stops in a
/// state it cannot be woken from. Cutting at the marker is therefore what keeps one decoder
/// alive for a whole connection — which is required, because the compressor may refer back
/// into an earlier message and only a reader that still holds that window can decode it.
pub struct ZlibIn {
  reader : @deflate.Reader
  // The compressed octets since the last boundary, and the container's two header octets
  // until anything else can be read.
  pending : @buffer.Buffer
  header : @buffer.Buffer
  mut started : Bool
}

///|
pub fn ZlibIn::new() -> ZlibIn {
  {
    reader: @deflate.Reader::new(),
    pending: @buffer.Buffer(),
    header: @buffer.Buffer(),
    started: false,
  }
}

///|
/// Every message `chunk` completes, in order. A message split across two chunks is completed by
/// the second; a chunk that carries the end of one and the whole of the next gives two.
pub fn ZlibIn::feed(
  self : ZlibIn,
  chunk : Bytes,
) -> Array[Bytes] raise @thrift.ThriftError {
  let body = if self.started {
    chunk
  } else {
    // The container's two octets, which may arrive split or with the first message behind
    // them.
    self.header.write_bytesview(chunk)
    let head = self.header.to_bytes()
    if head.length() < 2 {
      return []
    }
    self.started = true
    head[2:].to_owned()
  }
  self.pending.write_bytesview(body)
  let out : Array[Bytes] = []
  for ;; {
    let data = self.pending.to_bytes()
    let end = match sync_end(data) {
      None => break
      Some(end) => end
    }
    let segment = data[0:end].to_owned()
    let rest = data[end:].to_owned()
    self.pending.reset()
    self.pending.write_bytesview(rest)
    let plain = self.reader.flush(segment) catch {
      _ => raise @thrift.Malformed("the zlib stream would not inflate")
    }
    out.push(plain)
  }
  out
}

///|
/// Where the first synchronising flush in `data` ends, which is four octets past the start of
/// its marker.
fn sync_end(data : Bytes) -> Int32? {
  let mut at = 0
  let last = data.length() - 4
  while at <= last {
    if data[at] == b'\x00' &&
      data[at + 1] == b'\x00' &&
      data[at + 2] == b'\xff' &&
      data[at + 3] == b'\xff' {
      return Some(at + 4)
    }
    at = at + 1
  }
  None
}

// -- the server -------------------------------------------------------------

///|
/// Serve `processor` on `host:port` over `wire`, until the listener fails. Each connection gets
/// its own protocol object — a compact reader's field-id deltas and a text reader's cursor are
/// the connection's state — and its own task.
pub async fn[P : @thrift.Protocol] serve_thrift_wire(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 9090,
  wire~ : ThriftWire,
  processor : @thrift.Processor,
  make : () -> P,
) -> Unit {
  serve_thrift_wire_on(bind_thrift(host~, port~), wire~, processor, make)
}

///|
/// The same on a socket that is already bound, the form a caller needs when it must learn the
/// port before the accept loop starts.
pub async fn[P : @thrift.Protocol] serve_thrift_wire_on(
  listener : @tcp.Listener,
  wire~ : ThriftWire,
  processor : @thrift.Processor,
  make : () -> P,
) -> Unit {
  @async.with_task_group(group => {
    for ;; {
      let (conn, _) = listener.accept() catch { _ => continue }
      group.spawn_bg(allow_failure=true, () => {
        defer conn.close()
        serve_one(conn, wire, processor, make) catch {
          _ => ()
        }
      })
    }
  })
}

///|
async fn[P : @thrift.Protocol] serve_one(
  conn : @tcp.Conn,
  wire : ThriftWire,
  processor : @thrift.Processor,
  make : () -> P,
) -> Unit raise @thrift.ThriftError {
  match wire {
    Framed => serve_framed(conn, processor, make)
    Buffered => serve_stream(conn, processor, make)
    Zlib => serve_zlib(conn, processor, make)
    Http => {
      serve_http(conn, processor, make)
      ()
    }
  }
}

///|
/// Frames: a length in front of every message, read whole before the dispatch sees it.
async fn[P : @thrift.Protocol] serve_framed(
  conn : @tcp.Conn,
  processor : @thrift.Processor,
  make : () -> P,
) -> Unit raise @thrift.ThriftError {
  let proto : &@thrift.Protocol = make()
  for ;; {
    let head = conn.read_exactly(4) catch { _ => break }
    let len = @thrift.frame_len(head)
    if len < 0 || len > @thrift.max_frame {
      break
    }
    let body = conn.read_exactly(len) catch { _ => break }
    let reply = processor.process(proto, body)
    if reply.length() > 0 {
      conn.write(@thrift.frame(reply)) catch {
        _ => break
      }
    }
  }
}

///|
/// A stream with no length in front of its messages. What arrives is decompressed as it comes,
/// and every whole message in the buffer is answered: the leftover stays for the next read,
/// which is what a message split across two packets needs.
async fn[P : @thrift.Protocol] serve_stream(
  conn : @tcp.Conn,
  processor : @thrift.Processor,
  make : () -> P,
) -> Unit raise @thrift.ThriftError {
  let proto : &@thrift.Protocol = make()
  // The octets no message has claimed yet.
  let pending = @buffer.Buffer()
  for ;; {
    let chunk = conn.read_some() catch { _ => break }
    let bytes = match chunk {
      None => break
      Some(bytes) => bytes
    }
    if bytes.length() == 0 {
      break
    }
    pending.write_bytesview(bytes)
    for ;; {
      let data = pending.to_bytes()
      let length = @thrift.message_len(proto, data)
      let length = match length {
        None => break
        Some(length) => length
      }
      if length <= 0 || length > data.length() {
        raise @thrift.Malformed(
          "a message longer than the octets that carried it",
        )
      }
      let message = data[0:length].to_owned()
      let rest = data[length:].to_owned()
      pending.reset()
      pending.write_bytesview(rest)
      let reply = processor.process(proto, message)
      if reply.length() > 0 {
        conn.write(reply) catch {
          _ => break
        }
      }
    }
  }
}
