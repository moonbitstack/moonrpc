///|
/// Register a bidirectional-streaming handler. The factory runs once per call and
/// returns a `BidiHandler` whose `on_message` fires per request message (its
/// replies stream out immediately) and whose `on_end` fires at half-close.
pub fn H2Server::register_bidi(
  self : H2Server,
  path : String,
  factory : (@stream.RpcContext) -> @stream.BidiHandler,
) -> Unit {
  self.handlers[path] = Bidi(factory)
}

///|
/// End the connection with `code` and `why`, as a fault of the server's own finding: the
/// frames that report it, after which `closing` is set. A driver uses this for a fault it
/// detects while reading — a frame over the size the server advertised never becomes a
/// `Frame` at all, so the engine cannot be the one to notice.
pub fn H2Server::fail(
  self : H2Server,
  code : Int32,
  why : String,
) -> Array[@http2.Frame] {
  self.report(@h2.ConnFault(code~, why~))
}

///|
/// Whether the peer has sent GOAWAY; the driver stops accepting new streams once
/// this is set.
pub fn H2Server::goaway_received(self : H2Server) -> Bool {
  self.goaway_received
}

///|
/// The server's opening frames (RFC 7540 §3.5): a SETTINGS frame disabling server push
/// and naming how many streams this connection will run at once. Sent immediately after
/// the client connection @http2.preface is validated, before any request frame is read.
pub fn H2Server::preface(self : H2Server) -> Array[@http2.Frame] {
  self.settings_sent_at = Some((self.clock)())
  [
    Settings(
      params=[
        (@http2.settings_enable_push, 0),
        (@http2.settings_max_concurrent_streams, self.max_streams),
      ],
      ack=false,
    ),
  ]
}

///|
/// Announce a settings change of our own: a SETTINGS frame the peer must acknowledge. A
/// setting the server enforces on arrival is applied now as well, since a peer cannot be
/// held to a limit it has not been told about either way.
pub fn H2Server::announce(
  self : H2Server,
  params : Array[(Int32, Int32)],
) -> Array[@http2.Frame] {
  for p in params {
    self.apply_setting(p.0, p.1)
  }
  self.settings_sent_at = Some((self.clock)())
  [Settings(params~, ack=false)]
}

///|
/// Set how many streams this connection may run at once. The value is both advertised
/// as `SETTINGS_MAX_CONCURRENT_STREAMS` and enforced on arrival, so set it before
/// `@http2.preface` and the peer is told exactly what it will be held to.
pub fn H2Server::set_max_streams(self : H2Server, n : Int32) -> Unit {
  self.max_streams = n
}

///|
/// Compress replies with `encoding` whenever the caller's `grpc-accept-encoding` lists it;
/// a caller that did not ask for it gets identity, as gRPC requires. A server left alone
/// sends identity, since compressing costs both ends CPU.
pub fn H2Server::set_encoding(
  self : H2Server,
  encoding : @wire.Encoding,
) -> Unit {
  self.encoding = encoding
}

///|
/// Report every call on this connection to `handler`, as grpc-go's `stats.Handler`
/// receives them: begin, each header and payload that moves, and how the call ended.
pub fn H2Server::set_stats_handler(
  self : H2Server,
  handler : @wire.StatsHandler,
) -> Unit {
  self.stats = Some(handler)
}

///|
/// The method part of a `/pkg.Service/Method` path.
fn method_name(path : String) -> String {
  let mut cut = 0
  let mut i = 0
  for ch in path {
    i = i + 1
    if ch == '/' {
      cut = i
    }
  }
  path.exact_view(start=cut, end=path.length()).to_owned()
}

///|
/// Cap the messages this server will accept and send, in octets. A larger incoming message
/// ends its call with RESOURCE_EXHAUSTED rather than pinning the memory the length prefix
/// declares; a larger reply ends its call the same way instead of going out.
pub fn H2Server::set_max_message_size(
  self : H2Server,
  recv~ : Int32 = @wire.max_message_size,
  send~ : Int32 = @wire.max_message_size,
) -> Unit {
  self.max_recv = recv
  self.max_send = send
}

///|
/// Hold peers to `policy`: PINGs closer together than its `min_ping_interval` are strikes,
/// and a peer that runs out of them is answered `GOAWAY(ENHANCE_YOUR_CALM)`. The driver
/// uses the same policy's `time` and `timeout` to ping an idle connection and to declare it
/// dead. Off by default: a server that sets no policy accepts any PING rate.
pub fn H2Server::set_keepalive(
  self : H2Server,
  policy : @wire.ServerKeepalive,
) -> Unit {
  self.keepalive = Some(policy)
  self.pings = Some(policy.ping_guard(now=(self.clock)()))
}

///|
/// Dispatch finished calls to the driver instead of running them inside `feed`. A
/// concurrent server hands every unary, server- and client-streaming call to the driver as
/// a [`Call`], which runs it on a task of its own, so one slow handler no longer holds up
/// the other streams on the connection; a pushed handler needs this to run at all. A
/// bidirectional call stays on the engine's thread, since its handler is answered message
/// by message as they arrive.
pub fn H2Server::concurrent(self : H2Server, on~ : Bool = true) -> Unit {
  self.concurrent = on
}

///|
/// Take the calls waiting to be run, emptying the queue. A driver calls this after every
/// `feed` and starts a task for each.
pub fn H2Server::take_calls(self : H2Server) -> Array[Call] {
  let calls = self.calls
  self.calls = []
  calls
}

///|
/// Append reply messages to a call the driver is running, and frame what the windows now
/// allow. A call the engine has already ended — its deadline passed, the peer reset it —
/// takes nothing more.
pub fn H2Server::push(
  self : H2Server,
  id : Int32,
  messages : Array[Bytes],
) -> Array[@http2.Frame] {
  let s = match self.streams.get(id) {
    Some(s) => s
    None => return []
  }
  if s.trailers_sent || s.state is Closed {
    return []
  }
  for m in messages {
    self.enqueue(s, m)
  }
  self.produce(s) catch {
    f => self.report(f)
  }
}

///|
/// Close a call the driver was running: its context says how it ended (a handler that
/// called `ctx.fail` ends it with that status), the body is complete, and the trailers
/// follow. Nothing is sent for a call the engine has already ended.
pub fn H2Server::end(self : H2Server, id : Int32) -> Array[@http2.Frame] {
  let s = match self.streams.get(id) {
    Some(s) => s
    None => return []
  }
  if s.trailers_sent || s.state is Closed {
    return []
  }
  match s.ctx.status_fail {
    Some((code, message)) => {
      s.status_code = code
      s.status_message = message
      // Nothing has been written yet, so the status is the whole response.
      if !s.started_response {
        s.trailers_only = true
      }
    }
    None => ()
  }
  s.started_response = true
  s.response_ended = true
  self.produce(s) catch {
    f => self.report(f)
  }
}

///|
/// The streams the engine has ended since the last call — a deadline that passed, a reset
/// from the peer — so the driver can stop the tasks behind them. Taking the list clears it.
pub fn H2Server::ended_streams(self : H2Server) -> Array[Int32] {
  let ids = self.ended
  self.ended = []
  ids
}

///|
/// Install the clock the engine measures `grpc-timeout` deadlines against: a function
/// returning the current time in milliseconds on any monotonic scale. The engine is a
/// pure state machine with no clock of its own, so until one is installed every
/// deadline is inert; the native driver installs `@async.now`.
pub fn H2Server::set_clock(self : H2Server, clock : () -> Int64) -> Unit {
  self.clock = clock
}

///|
/// Frames for a graceful shutdown: a GOAWAY announcing `last_stream_id` — the highest
/// client stream the server will still process (RFC 7540 §6.8) — with NO_ERROR, so
/// the peer opens no new streams while in-flight ones finish. The driver writes these
/// before closing the connection. A stream opened above `last_stream_id` afterwards is
/// declined with RST_STREAM(REFUSED_STREAM), which tells the client it was never
/// processed and can be re-issued elsewhere.
pub fn H2Server::goaway(
  self : H2Server,
  last_stream_id : Int32,
) -> Array[@http2.Frame] {
  self.drained = Some(last_stream_id)
  [GoAway(last_stream_id~, error_code=@http2.error_no_error, debug=b"")]
}

///|
/// Whether a connection error has been reported. The GOAWAY carrying it came back from
/// the `feed` that found it, so the driver writes that and then closes; the engine
/// processes nothing more (RFC 9113 §5.4.1).
pub fn H2Server::closing(self : H2Server) -> Bool {
  self.closing
}

// -- small octet helpers ----------------------------------------------------

///|
/// @http2.Frame an HPACK header block as HEADERS plus, when it exceeds the peer's
/// `SETTINGS_MAX_FRAME_SIZE`, one or more CONTINUATION frames (RFC 7540 §4.3 / §6.10):
/// the block is split into `max_frame`-sized fragments, the first a HEADERS with
/// `end_headers=false`, the rest CONTINUATION, the last carrying `end_headers=true`.
fn emit_header_frames(
  stream_id : Int32,
  block : Bytes,
  end_stream : Bool,
  max_frame_in : Int32,
) -> Array[@http2.Frame] {
  // Never fragment at zero: a bad peer MAX_FRAME_SIZE is clamped on apply, but floor
  // here too so the split loop always advances rather than looping on empty chunks.
  let max_frame = if max_frame_in < 1 {
    @wire.default_max_frame_size
  } else {
    max_frame_in
  }
  let frames : Array[@http2.Frame] = []
  if block.length() <= max_frame {
    frames.push(
      Headers(
        stream_id~,
        fragment=block,
        end_stream~,
        end_headers=true,
        priority=None,
        padding=0,
      ),
    )
    return frames
  }
  frames.push(
    Headers(
      stream_id~,
      fragment=block[0:max_frame].to_owned(),
      end_stream~,
      end_headers=false,
      priority=None,
      padding=0,
    ),
  )
  let mut off = max_frame
  while off < block.length() {
    let n = if block.length() - off < max_frame {
      block.length() - off
    } else {
      max_frame
    }
    let chunk = block[off:off + n].to_owned()
    off = off + n
    frames.push(
      Continuation(
        stream_id~,
        fragment=chunk,
        end_headers=off >= block.length(),
      ),
    )
  }
  frames
}

///|
/// Serialize a `google.rpc.Status` (`code` = 1, `message` = 2, repeated `details` =
/// 3, each an already-serialized `google.protobuf.Any`) to its protobuf wire bytes —
/// the payload of the `grpc-status-details-bin` trailer that carries rich errors.
fn encode_status_details(
  code : Int32,
  message : String,
  details : Array[Bytes],
) -> Bytes {
  let status = @gen.Status::new()
  status.set_code(code)
  status.set_message_field(message)
  for d in details {
    let any = @protobuf.Any::new()
    @mpproto.decode(d[:], any) catch {
      _ => continue
    }
    status.details.push(any)
  }
  @mpproto.encode(status) catch {
    _ => b""
  }
}
