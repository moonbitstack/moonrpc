///|
/// Percent-encode a `grpc-message` value (gRPC spec §"Responses"): a UTF-8 string
/// whose bytes outside printable ASCII `%x20-%x7E`, and `%` itself, are written as
/// `%XX` with uppercase hex. Lets a status message carry spaces, punctuation, and
/// non-ASCII text on the header line safely.
fn percent_encode(msg : String) -> Bytes {
  // RFC 3986's unreserved set plus the rest of printable ASCII, which is what
  // gRPC keeps and no URI component does.
  @utf8.encode(@moonurl.escape_text(msg, spare=grpc_safe))
}

///|
/// The printable ASCII a `grpc-message` leaves as it is beyond RFC 3986's unreserved
/// characters: everything from space to `~` except `%`, which introduces an escape.
let grpc_safe : String = " !\"#$&'()*+,/:;<=>?@[\\]^`{|}"

///|
/// The value of the first header named `name` in `headers`, or `None`.
fn header_value(headers : Array[@header.Header], name : Bytes) -> Bytes? {
  for h in headers {
    if h.name == name {
      return Some(h.value)
    }
  }
  None
}

///|
/// Whether `b` begins with `prefix`.
fn starts_with(b : Bytes, prefix : Bytes) -> Bool {
  if b.length() < prefix.length() {
    return false
  }
  for i = 0; i < prefix.length(); i = i + 1 {
    if b[i] != prefix[i] {
      return false
    }
  }
  true
}

///|
/// How to refuse a request that is not a gRPC call — the HTTP `:status` to answer with,
/// the `grpc-status` to pair with it, and why — or `None` when it is one. gRPC
/// PROTOCOL-HTTP2 fixes the request line: `:method` is POST, `te` carries `trailers`,
/// and `content-type` begins `application/grpc`. The content-type check is the one the
/// spec gives a status of its own (415), and it is the load-bearing one: without it a
/// browser form post or a health-checking GET is dispatched as a call and answered
/// 200 + `grpc-status`, which every non-gRPC client reads as success.
fn request_reject(headers : Array[@header.Header]) -> (Int32, Int32, String)? {
  match header_value(headers, b"content-type") {
    Some(ct) if starts_with(ct, b"application/grpc") => ()
    _ =>
      return Some(
        (
          415,
          @wire.Status::code(InvalidArgument),
          "content-type is not application/grpc",
        ),
      )
  }
  match header_value(headers, b":method") {
    Some(m) if m == b"POST" => ()
    _ => return Some((405, @wire.Status::code(Internal), ":method is not POST"))
  }
  match header_value(headers, b"te") {
    Some(te) if te == b"trailers" => ()
    _ =>
      return Some(
        (400, @wire.Status::code(Internal), "te: trailers is missing"),
      )
  }
  None
}

///|
/// Pull every complete length-prefixed message now buffered on this stream into
/// `req_msgs`, advancing the read cursor. Partial trailing bytes stay buffered for
/// a later DATA frame to complete.
fn drain_messages(server : H2Server, s : SrvStream, max~ : Int32) -> Unit {
  let all = s.data.to_bytes()
  let n = all.length()
  let mut off = s.req_off
  while n - off >= 5 {
    let compressed = all[off].to_int() != 0
    let len = @wire.message_len(all[:], at=off).unwrap()
    // A high-bit-set prefix decodes negative; either that or a length past the cap is
    // rejected before it can drive an out-of-bounds slice or pin unbounded buffer.
    if len < 0 || len > max {
      s.oversize = true
      break
    }
    if n - off < 5 + len {
      break
    }
    // The message-encoding flag (byte 0): a set flag means the body is compressed
    // with the call's grpc-encoding. We decode `gzip` in place; any other encoding
    // (or a gzip member that fails to inflate) is flagged rather than handed to the
    // handler as if the compressed bytes were the message.
    if compressed {
      let body = all[off + 5:off + 5 + len].to_owned()
      match @wire.Encoding::of(s.req_encoding[:]) {
        // The flag says the body is compressed, so `identity` is a contradiction: the
        // body cannot be both compressed and not.
        Some(@wire.Encoding::Identity) => s.compressed_unsupported = true
        // A body that will not decode is flagged rather than handed to the handler as
        // if the compressed bytes were the message.
        Some(encoding) =>
          match encoding.decode(body[:]) {
            Some(m) => {
              s.req_msgs.push(m)
              match server.stats {
                Some(h) => (h.rpc)(@wire.RpcStats::InPayload(length=m.length()))
                None => ()
              }
            }
            None => s.compressed_unsupported = true
          }
        None => s.compressed_unsupported = true
      }
    } else {
      let body = all[off + 5:off + 5 + len].to_owned()
      s.req_msgs.push(body)
      match server.stats {
        Some(h) => (h.rpc)(@wire.RpcStats::InPayload(length=body.length()))
        None => ()
      }
    }
    off = off + 5 + len
  }
  s.req_off = off
}

// -- the frame-processing core ----------------------------------------------

///|
fn H2Server::stream(self : H2Server, id : Int32) -> SrvStream {
  match self.streams.get(id) {
    Some(s) => s
    None => {
      let s = SrvStream::new(id, self.remote_initial_window)
      self.streams[id] = s
      s
    }
  }
}

///|
/// Apply a peer SETTINGS parameter. A change to `INITIAL_WINDOW_SIZE` retroactively
/// shifts every open stream's send window by the delta (RFC 7540 §6.9.2).
fn H2Server::apply_setting(self : H2Server, id : Int32, value : Int32) -> Unit {
  if id == @http2.settings_initial_window_size {
    // Ignore an out-of-range window (RFC 7540 §6.5.2 caps it at 2^31-1; a value with
    // the high bit set decodes negative here) rather than corrupting send-window math.
    if value < 0 {
      return
    }
    let delta = value - self.remote_initial_window
    self.remote_initial_window = value
    for _, s in self.streams {
      s.send_window = @h2.add_window(s.send_window, delta)
    }
  } else if id == @http2.settings_max_frame_size {
    // Clamp to the RFC 7540 §6.5.2 range [2^14, 2^24-1]; a smaller value (e.g. 0)
    // would stall header emission in an endless empty-CONTINUATION loop.
    self.remote_max_frame = if value < @wire.default_max_frame_size {
      @wire.default_max_frame_size
    } else if value > 0xFFFFFF {
      0xFFFFFF
    } else {
      value
    }
  } else if id == @http2.settings_header_table_size {
    if value >= 0 {
      self.encoder.table.resize(value)
      self.size_update = Some(value)
    }
  }
}

///|
/// Emit a connection-level WINDOW_UPDATE when the connection receive window has fallen
/// below half the default, replenishing it to the default (a simple, correct
/// auto-tuning policy; RFC 7540 §6.9).
fn H2Server::credit_conn(self : H2Server) -> Array[@http2.Frame] {
  if self.conn_recv_window < @wire.default_window_size / 2 {
    let inc = @wire.default_window_size - self.conn_recv_window
    self.conn_recv_window = self.conn_recv_window + inc
    return [WindowUpdate(stream_id=0, increment=inc)]
  }
  []
}

///|
/// Emit connection- and stream-level WINDOW_UPDATE frames when a receive window
/// has fallen below half the default, replenishing it to the default.
fn H2Server::replenish(self : H2Server, s : SrvStream) -> Array[@http2.Frame] {
  let frames = self.credit_conn()
  let threshold = @wire.default_window_size / 2
  if s.recv_window < threshold {
    let inc = @wire.default_window_size - s.recv_window
    s.recv_window = s.recv_window + inc
    frames.push(WindowUpdate(stream_id=s.id, increment=inc))
  }
  frames
}

///|
/// Feed one decoded incoming frame to the engine, advancing all state and
/// returning the frames to write back (SETTINGS ack, PING pong, WINDOW_UPDATE,
/// and — as the request stream progresses — the framed gRPC response messages and
/// trailers). A protocol fault comes back as the frames that report it rather than
/// as a raise the driver can only discard: RST_STREAM for a stream error, and for a
/// connection error a GOAWAY, after which `closing` is set and every later frame is
/// ignored (RFC 9113 §5.4).
pub fn H2Server::feed(
  self : H2Server,
  frame : @http2.Frame,
) -> Array[@http2.Frame] {
  if self.closing {
    return []
  }
  self.step(frame) catch {
    f => self.report(f)
  }
}

///|
/// Turn a fault into the frames that report it and leave the engine in the state that
/// report implies. A stream error also hands back the connection-window credit the dead
/// stream's octets were counted against: the peer spent them on a window it shares with
/// every other stream, and a connection that never returns them stalls a window's worth
/// at a time.
fn H2Server::report(self : H2Server, f : @h2.Fault) -> Array[@http2.Frame] {
  let frames : Array[@http2.Frame] = []
  match f {
    ConnFault(..) => self.closing = true
    // The RST_STREAM about to go out closes the stream, so the response the handler
    // may already have queued on it must not follow it onto the wire.
    StreamFault(id~, ..) => {
      if self.streams.get(id) is Some(s) {
        s.retire()
      }
      for g in self.credit_conn() {
        frames.push(g)
      }
    }
  }
  for g in fault_frames(f, self.last_client_stream) {
    frames.push(g)
  }
  frames
}

///|
/// Expire every call whose deadline has passed, returning the frames that end them.
/// The driver calls this on whatever schedule it keeps time on; the engine also checks
/// the deadline whenever a stream advances, so a call that is making progress never
/// needs a tick to be cut off.
pub fn H2Server::tick(self : H2Server) -> Array[@http2.Frame] {
  if self.closing {
    return []
  }
  // A peer that never acknowledges our SETTINGS is not reading what we send: at the limit
  // gRPC uses (ten seconds) the connection is over, rather than a server waiting for ever
  // on a handshake half done.
  match self.settings_sent_at {
    Some(at) =>
      if (self.clock)() - at > settings_ack_timeout {
        return self.report(
          @h2.ConnFault(
            code=@http2.error_settings_timeout,
            why="SETTINGS not acknowledged",
          ),
        )
      }
    None => ()
  }
  self.sweep() catch {
    f => self.report(f)
  }
}

///|
/// Whether this stream's deadline has passed on the installed clock.
fn H2Server::past_deadline(self : H2Server, s : SrvStream) -> Bool {
  match s.deadline_at {
    Some(t) => (self.clock)() >= t
    None => false
  }
}

///|
/// End a call whose deadline has passed with DEADLINE_EXCEEDED — the status gRPC's
/// table has both ends generate. Anything the handler produced after the deadline goes
/// no further: the client has stopped waiting for it. A client still sending gets a
/// RST_STREAM too, since trailers alone leave the stream half-open and the peer free to
/// go on filling buffers for a call that is over.
fn H2Server::expire(
  self : H2Server,
  s : SrvStream,
) -> Array[@http2.Frame] raise @h2.Fault {
  s.out = b""
  s.out_off = 0
  s.status_code = @wire.Status::code(DeadlineExceeded)
  s.status_message = "deadline exceeded"
  if !s.headers_sent {
    s.trailers_only = true
  }
  s.started = true
  s.finalized = true
  s.response_ended = true
  self.ended.push(s.id)
  let frames = self.produce(s)
  if !s.end_stream_recv {
    frames.push(RstStream(stream_id=s.id, error_code=@http2.error_no_error))
    s.retire()
  }
  frames
}
