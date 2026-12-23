// The pure server-side HTTP/2 protocol engine that turns a stream of decoded
// frames into a stream of frames to send back — the transport-independent core
// of a gRPC server. It drives the §5.1 stream state machine, the stateful HPACK
// encoder/decoder, and connection- and stream-level flow control (RFC 7540 §6.9),
// routing a completed `application/grpc` request to one of the four call kinds
// (unary / server- / client- / bidi-streaming) and framing each produced message
// as its own length-prefixed DATA, closed by `grpc-status` trailers. No sockets
// and no async here: `feed` is a total function over frames, so the whole engine
// runs in-memory on every backend; the socket driver in `net/` only pumps bytes.

///|
/// How long a peer has to acknowledge a SETTINGS frame before the connection is given up
/// on: ten seconds, the value gRPC core uses for `SETTINGS` timeouts.
pub let settings_ack_timeout : Int64 = 10_000L

///|
/// The `SETTINGS_MAX_CONCURRENT_STREAMS` the server advertises and enforces unless a
/// caller says otherwise: 100, the value gRPC and nghttp2 both settle on. RFC 9113
/// §5.1.2 leaves the setting unset by default, which means unbounded — and every live
/// stream holds a request buffer, so a peer that opens streams and never finishes them
/// pins memory for as long as the connection lasts.
pub let default_max_streams : Int32 = 100

///|
/// One server-side stream: its lifecycle state, the accumulating request header
/// block and DATA (with a cursor over the length-prefixed messages already pulled
/// out of it), the per-stream flow-control windows, and the response side — the
/// bytes still to send, whether the initial HEADERS and the trailers have gone
/// out, and any live bidi call state.
pub(all) struct SrvStream {
  id : Int32
  mut state : @stream.StreamState
  header_block : Buffer
  data : Buffer
  mut req_off : Int32
  req_msgs : Array[Bytes]
  mut bidi_processed : Int32
  mut headers_complete : Bool
  // A field block is open: the last HEADERS/CONTINUATION left END_HEADERS clear, so a
  // CONTINUATION is expected next and any other frame — or a CONTINUATION without this
  // set — is a §6.10 violation.
  mut in_headers : Bool
  mut end_stream_recv : Bool
  mut path : String
  mut ctx : @stream.RpcContext
  // When the call's `grpc-timeout` runs out, on the clock the driver installed. `None`
  // when the request carried no timeout.
  mut deadline_at : Int64?
  mut recv_window : Int32
  mut send_window : Int32
  mut out : Bytes
  mut out_off : Int32
  mut started : Bool
  mut started_response : Bool
  mut response_ended : Bool
  mut finalized : Bool
  mut trailers_only : Bool
  // The `:status` of the response. A gRPC call is always 200 and carries its outcome in
  // `grpc-status`; a request that is not a gRPC call at all is answered with a real HTTP
  // status instead, so a plain HTTP client cannot read the refusal as a success.
  mut http_status : Int32
  mut status_code : Int32
  mut status_message : String
  // The call's `grpc-encoding` (empty when absent, i.e. identity). A compressed
  // message under `gzip` is inflated in-place; under any other encoding the call is
  // answered with UNIMPLEMENTED rather than misreading the compressed bytes.
  mut req_encoding : Bytes
  // What the caller said it will decode (`grpc-accept-encoding`), consulted once the
  // request headers are in, so the replies go out in an encoding it can read.
  mut accept_encodings : Bytes
  // The encoding the replies actually go out under: the server's choice when the caller
  // listed it, identity otherwise.
  mut resp_encoding : @wire.Encoding
  // A compressed request arrived under an encoding we cannot decode (or a gzip member
  // that failed to inflate). Answered with UNIMPLEMENTED, since we could not recover
  // the message the handler was meant to see.
  mut compressed_unsupported : Bool
  // A request message declared a length past `max_message_size` (or a negative length
  // from a high-bit-set prefix). Answered with RESOURCE_EXHAUSTED instead of trusting
  // the length to slice the buffer.
  mut oversize : Bool
  mut headers_sent : Bool
  mut trailers_sent : Bool
  // Whether the response's initial header has been reported to the stats handler,
  // so it fires once, before the first payload, not again per message.
  mut stats_header : Bool
  mut bidi : @stream.BidiHandler?
}

///|
fn SrvStream::new(id : Int32, send_window : Int32) -> SrvStream {
  {
    id,
    state: Idle,
    header_block: Buffer(),
    data: Buffer(),
    req_off: 0,
    req_msgs: [],
    bidi_processed: 0,
    headers_complete: false,
    in_headers: false,
    end_stream_recv: false,
    path: "",
    ctx: @stream.RpcContext::empty(),
    deadline_at: None,
    recv_window: @wire.default_window_size,
    send_window,
    out: b"",
    out_off: 0,
    started: false,
    started_response: false,
    response_ended: false,
    finalized: false,
    trailers_only: false,
    http_status: 200,
    status_code: 0,
    status_message: "",
    req_encoding: b"",
    accept_encodings: b"",
    resp_encoding: @wire.Encoding::Identity,
    compressed_unsupported: false,
    oversize: false,
    headers_sent: false,
    trailers_sent: false,
    stats_header: false,
    bidi: None,
  }
}

///|
/// End a stream a RST_STREAM has crossed in either direction. §5.1 closes it the
/// moment the reset is sent or received and §5.4.2 forbids any further frame on it,
/// so leaving the state alone would let `advance` go on serving a stream the peer has
/// been told is dead. The map entry survives — callers still ask a finished stream for
/// its state — but its buffers do not, on the same reasoning as the trailers path.
fn SrvStream::retire(self : SrvStream) -> Unit {
  self.state = Closed
  self.in_headers = false
  self.header_block.reset()
  self.data.reset()
  self.req_msgs.clear()
  self.out = b""
  self.out_off = 0
}

///|
/// A call a concurrent server hands to its driver: the stream it belongs to, the context
/// the handler will see, the request messages it carries, and the way to run it. The
/// driver runs `run` on a task of its own and answers through the `Responder`, which comes
/// back into the engine as `push` and `end`.
pub(all) struct Call {
  id : Int32
  ctx : @stream.RpcContext
  requests : Array[Bytes]
  run : async (@stream.RpcContext, Array[Bytes], @stream.Responder) -> Unit
}

///|
/// The server side of one HTTP/2 connection: the HPACK codec pair, the live
/// streams, the connection-level flow-control windows, and the peer's settings
/// that bound what we may send. Persistent across the whole connection because
/// HPACK and flow control are stateful.
pub struct H2Server {
  handlers : Map[String, @stream.Handler]
  encoder : @hpack.Encoder
  decoder : @hpack.Decoder
  streams : Map[Int32, SrvStream]
  // The interceptor chain every call goes through, whatever its kind, outermost first.
  interceptors : Array[Interceptor]
  // What this server compresses replies with when the caller accepts it. Identity by
  // default: compression costs CPU on both ends, so it is opted into.
  mut encoding : @wire.Encoding
  // Whether a finished call is handed to the driver instead of being run inside `feed`.
  // Off, the engine runs handlers one at a time on the caller's thread — which is all a
  // pure in-memory engine can do, and what an in-process test wants.
  mut concurrent : Bool
  // The calls waiting for the driver, and the streams the engine has ended by deadline or
  // by a reset, so the driver knows which tasks to stop.
  mut calls : Array[Call]
  mut ended : Array[Int32]
  // The keepalive policy this server holds its peers to, and the guard that counts their
  // PINGs; `None` until a policy is set, which is the default — a server that says nothing
  // about PINGs takes them all.
  mut keepalive : @wire.ServerKeepalive?
  mut pings : @wire.PingGuard?
  // When the SETTINGS we sent last went out unanswered, so a peer that never acknowledges
  // them ends the connection instead of leaving us guessing (RFC 9113 §6.5.3).
  mut settings_sent_at : Int64?
  // The largest message this server will accept, and the largest it will send.
  mut max_recv : Int32
  mut max_send : Int32
  // Where this connection reports call and connection events, once a caller sets one.
  mut stats : @wire.StatsHandler?
  // A dynamic table size the peer asked for that no header block has announced yet: HPACK
  // wants the encoder to say the new size before it is used (RFC 7541 §6.3).
  mut size_update : Int32?
  mut conn_recv_window : Int32
  mut conn_send_window : Int32
  mut remote_initial_window : Int32
  mut remote_max_frame : Int32
  // How many streams this connection runs at once: what `@http2.preface` advertises as
  // SETTINGS_MAX_CONCURRENT_STREAMS and what a new HEADERS is measured against.
  mut max_streams : Int32
  // What the engine reads to tell whether a deadline has passed. Pure by default —
  // there is no clock a wasm build can read — so a driver installs a real one.
  mut clock : () -> Int64
  // The stream whose field block is still open, i.e. the one a CONTINUATION must
  // continue. §6.10 makes a field block a contiguous run of frames, so while this is
  // set nothing else may arrive on any stream.
  mut continuing : Int32?
  mut goaway_received : Bool
  // The highest client stream id opened so far. A new HEADERS must use an odd id
  // strictly greater than this (RFC 7540 §5.1.1); anything else is a PROTOCOL_ERROR.
  mut last_client_stream : Int32
  // A connection error has been reported. The GOAWAY that says so was returned by the
  // `feed` that found it; nothing after it is processed (RFC 9113 §5.4.1).
  mut closing : Bool
  // The last stream id our own GOAWAY announced, once one has gone out. A HEADERS
  // opening a stream above it is declined with REFUSED_STREAM rather than served,
  // because we already told the peer we would not get to it (RFC 9113 §6.8).
  mut drained : Int32?
}

///|
/// A fresh server engine with no registered handlers. Flow-control windows start
/// at the HTTP/2 defaults until the peer's SETTINGS adjust them.
pub fn H2Server::new() -> H2Server {
  {
    handlers: Map([]),
    encoder: @hpack.Encoder::new(),
    decoder: @hpack.Decoder::new(),
    streams: Map([]),
    interceptors: [],
    encoding: @wire.Encoding::Identity,
    concurrent: false,
    calls: [],
    ended: [],
    keepalive: None,
    pings: None,
    settings_sent_at: None,
    max_recv: @wire.max_message_size,
    max_send: @wire.max_message_size,
    stats: None,
    size_update: None,
    conn_recv_window: @wire.default_window_size,
    conn_send_window: @wire.default_window_size,
    remote_initial_window: @wire.default_window_size,
    remote_max_frame: @wire.default_max_frame_size,
    max_streams: default_max_streams,
    clock: () => 0L,
    continuing: None,
    goaway_received: false,
    last_client_stream: 0,
    closing: false,
    drained: None,
  }
}

///|
/// Register a unary handler for a fully-qualified gRPC path (`/pkg.Service/Method`):
/// one request message in, one reply message out. An unmatched path gets a
/// trailers-only `grpc-status: 12` (UNIMPLEMENTED) response.
pub fn H2Server::register(
  self : H2Server,
  path : String,
  handler : (Bytes) -> Bytes,
) -> Unit {
  self.handlers[path] = Unary((_ctx, req) => handler(req))
}

///|
/// Drop everything the engine still holds for a finished stream. The map is only ever
/// inserted into otherwise, so a long-lived connection would keep one full request and
/// response per RPC it has ever served. An unknown id is a no-op.
pub fn H2Server::release(self : H2Server, id : Int32) -> Unit {
  self.streams.remove(id)
}

///|
/// Register a handler of any of the four gRPC call kinds.
pub fn H2Server::register_handler(
  self : H2Server,
  path : String,
  handler : @stream.Handler,
) -> Unit {
  self.handlers[path] = handler
}

///|
/// Register a unary handler that also sees the call context (metadata, deadline,
/// and the response metadata slots).
pub fn H2Server::register_unary(
  self : H2Server,
  path : String,
  handler : (@stream.RpcContext, Bytes) -> Bytes,
) -> Unit {
  self.handlers[path] = Unary(handler)
}

///|
/// Register a server-streaming handler: one request message, an ordered sequence
/// of reply messages, each framed as its own gRPC message.
pub fn H2Server::register_server_streaming(
  self : H2Server,
  path : String,
  handler : (@stream.RpcContext, Bytes) -> Array[Bytes],
) -> Unit {
  self.handlers[path] = ServerStreaming(handler)
}

///|
/// Register a client-streaming handler: every request message the client sends is
/// collected, and after the client half-closes the handler returns one reply.
pub fn H2Server::register_client_streaming(
  self : H2Server,
  path : String,
  handler : (@stream.RpcContext, Array[Bytes]) -> Bytes,
) -> Unit {
  self.handlers[path] = ClientStreaming(handler)
}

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

///|
/// Close out every stream whose deadline has passed. A stream that has already sent its
/// status is finished and out of the deadline's reach, whatever its state says.
fn H2Server::sweep(self : H2Server) -> Array[@http2.Frame] raise @h2.Fault {
  let frames : Array[@http2.Frame] = []
  for _, s in self.streams {
    if !(s.state is Closed) && !s.trailers_sent && self.past_deadline(s) {
      for f in self.expire(s) {
        frames.push(f)
      }
    }
  }
  frames
}

///|
/// Emit what a stream can send right now — or, once its deadline has passed, the frames
/// that end it instead. Every path that pushes a stream forward from outside `advance`
/// goes through here, so a WINDOW_UPDATE cannot nudge a call along after it is over.
fn H2Server::flush(
  self : H2Server,
  s : SrvStream,
) -> Array[@http2.Frame] raise @h2.Fault {
  if !s.trailers_sent && self.past_deadline(s) {
    return self.expire(s)
  }
  self.produce(s)
}

///|
/// Advance a stream by a received event, classifying a refused §5.1 transition.
fn recv_event(
  s : SrvStream,
  ev : @stream.StreamEvent,
) -> @stream.StreamState raise @h2.Fault {
  s.state.on_recv(ev) catch {
    InvalidTransition(m) | BadTimeout(m) =>
      raise transition_fault(s.id, s.state, m)
  }
}

///|
/// Advance a stream by an event we are sending. A refusal here is our own bug, not the
/// peer's, so it ends the connection with INTERNAL_ERROR rather than blaming a stream.
fn send_event(
  s : SrvStream,
  ev : @stream.StreamEvent,
) -> @stream.StreamState raise @h2.Fault {
  s.state.on_send(ev) catch {
    InvalidTransition(m) | BadTimeout(m) =>
      raise @h2.ConnFault(code=@http2.error_internal_error, why=m)
  }
}

///|
/// The frame-processing core. Everything that can go wrong is classified into an
/// `H2Fault`, which `feed` turns into the frames that report it.
fn H2Server::step(
  self : H2Server,
  frame : @http2.Frame,
) -> Array[@http2.Frame] raise @h2.Fault {
  // §6.10: a field block is a contiguous run of HEADERS then CONTINUATION. Nothing may
  // be interleaved into it — not a frame on another stream, not one on this one — so
  // while a block is open the only frame that can be processed is its continuation.
  if self.continuing is Some(id) {
    let continues = match frame {
      Continuation(stream_id~, ..) => stream_id == id
      _ => false
    }
    if !continues {
      raise @h2.ConnFault(
        code=@http2.error_protocol_error,
        why="frame interleaved into an open field block",
      )
    }
  }
  match frame {
    Settings(params~, ack~) =>
      if ack {
        self.settings_sent_at = None
        []
      } else {
        for p in params {
          self.apply_setting(p.0, p.1)
        }
        [Settings(params=[], ack=true)]
      }
    Ping(payload~, ack~) =>
      if ack {
        []
      } else {
        // A peer that pings faster than the policy allows is striking out; when it runs
        // out of strikes the connection ends with ENHANCE_YOUR_CALM, which is what tells a
        // client to slow down rather than to reconnect (gRPC A8).
        match self.pings {
          Some(watchdog) =>
            if watchdog.observe((self.clock)()) {
              raise @h2.ConnFault(
                code=@http2.error_enhance_your_calm,
                why="too many pings",
              )
            }
          None => ()
        }
        [Ping(payload~, ack=true)]
      }
    WindowUpdate(stream_id~, increment~) => {
      // §6.9: a zero increment credits nothing and is an error — on the connection
      // window the whole connection's, on a stream only that stream's.
      if increment == 0 {
        let why = "WINDOW_UPDATE with a zero increment"
        if stream_id == 0 {
          raise @h2.ConnFault(code=@http2.error_protocol_error, why~)
        }
        raise @h2.StreamFault(
          id=stream_id,
          code=@http2.error_protocol_error,
          why~,
        )
      }
      if stream_id == 0 {
        // §6.9.1: a window may not exceed 2^31-1, and the endpoint whose window would
        // overflow terminates rather than quietly clamping.
        if window_overflows(self.conn_send_window, increment) {
          raise @h2.ConnFault(
            code=@http2.error_flow_control_error,
            why="connection window over 2^31-1",
          )
        }
        self.conn_send_window = @h2.add_window(self.conn_send_window, increment)
      } else {
        let s = self.stream(stream_id)
        if window_overflows(s.send_window, increment) {
          raise @h2.StreamFault(
            id=stream_id,
            code=@http2.error_flow_control_error,
            why="stream window over 2^31-1",
          )
        }
        s.send_window = @h2.add_window(s.send_window, increment)
      }
      self.pump_all()
    }
    Headers(stream_id~, fragment~, end_stream~, end_headers~, ..) => {
      // §5.1.1: stream 0 is the connection control stream and carries no request.
      if stream_id == 0 {
        raise @h2.ConnFault(
          code=@http2.error_protocol_error,
          why="HEADERS on stream 0",
        )
      }
      // A HEADERS opening a new stream must carry an odd id strictly greater than any
      // client stream seen (RFC 7540 §5.1.1); an even/zero/re-used id would otherwise
      // silently open — or reopen — a stream on the wrong state.
      if self.streams.get(stream_id) is None {
        if !@stream.stream_is_client_initiated(stream_id) ||
          stream_id <= self.last_client_stream {
          raise @h2.ConnFault(
            code=@http2.error_protocol_error,
            why="invalid client stream id " + stream_id.to_string(),
          )
        }
        // §6.8: we already named the last stream we would handle, so this one is
        // declined outright — REFUSED_STREAM says it was never processed.
        match self.drained {
          Some(last) if stream_id > last =>
            raise @h2.StreamFault(
              id=stream_id,
              code=@http2.error_refused_stream,
              why="server is draining",
            )
          _ => ()
        }
        // §5.1.2: the peer was told how many streams it may run at once, and one over
        // that is refused rather than served — REFUSED_STREAM says it was never
        // processed, so the client is free to re-issue it on another connection.
        if self.active_streams() >= self.max_streams {
          raise @h2.StreamFault(
            id=stream_id,
            code=@http2.error_refused_stream,
            why="over SETTINGS_MAX_CONCURRENT_STREAMS",
          )
        }
        self.last_client_stream = stream_id
      }
      let s = self.stream(stream_id)
      s.state = recv_event(s, Headers(end_stream~))
      s.header_block.write_bytesview(fragment)
      @h2.guard_header_size(s.header_block)
      if end_stream {
        s.end_stream_recv = true
      }
      if end_headers {
        self.complete_headers(s)
      } else {
        s.in_headers = true
        self.continuing = Some(stream_id)
      }
      self.advance(s)
    }
    Continuation(stream_id~, fragment~, end_headers~) => {
      if stream_id == 0 {
        raise @h2.ConnFault(
          code=@http2.error_protocol_error,
          why="CONTINUATION on stream 0",
        )
      }
      // §6.10: a CONTINUATION must follow a HEADERS or CONTINUATION that left
      // END_HEADERS clear. With no block open there is nothing to continue, and the
      // fragment cannot be handed to the decoder either, so the connection ends.
      let s = match self.streams.get(stream_id) {
        Some(s) if s.in_headers => s
        _ =>
          raise @h2.ConnFault(
            code=@http2.error_protocol_error,
            why="CONTINUATION with no field block in progress",
          )
      }
      s.header_block.write_bytesview(fragment)
      @h2.guard_header_size(s.header_block)
      if end_headers {
        self.continuing = None
        self.complete_headers(s)
      }
      self.advance(s)
    }
    Data(stream_id~, data~, end_stream~, padding~) => {
      // §6.1: DATA belongs to a stream, never to the connection.
      if stream_id == 0 {
        raise @h2.ConnFault(
          code=@http2.error_protocol_error,
          why="DATA on stream 0",
        )
      }
      // §6.9.1: the octets count against the connection window whatever becomes of the
      // stream, so this is charged before anything can refuse the frame — the peer has
      // already spent them, and a frame we go on to reject is credited back rather than
      // never counted at all. Overrunning the window we advertised is the one thing
      // that cannot be absorbed: it means the peer is not doing flow control.
      let flow_len = data.length() + padding + (if padding > 0 { 1 } else { 0 })
      self.conn_recv_window = self.conn_recv_window - flow_len
      if self.conn_recv_window < 0 {
        raise @h2.ConnFault(
          code=@http2.error_flow_control_error,
          why="DATA past the connection receive window",
        )
      }
      let s = self.stream(stream_id)
      s.state = recv_event(s, Data(end_stream~))
      s.recv_window = s.recv_window - flow_len
      if s.recv_window < 0 {
        raise @h2.StreamFault(
          id=stream_id,
          code=@http2.error_flow_control_error,
          why="DATA past the stream receive window",
        )
      }
      s.data.write_bytesview(data)
      if end_stream {
        s.end_stream_recv = true
      }
      let frames = self.replenish(s)
      for f in self.advance(s) {
        frames.push(f)
      }
      frames
    }
    RstStream(stream_id~, ..) => {
      // §6.4: RST_STREAM names the stream it resets; stream 0 names none.
      if stream_id == 0 {
        raise @h2.ConnFault(
          code=@http2.error_protocol_error,
          why="RST_STREAM on stream 0",
        )
      }
      match self.streams.get(stream_id) {
        Some(s) => {
          s.retire()
          self.ended.push(stream_id)
        }
        None => ()
      }
      []
    }
    GoAway(..) => {
      self.goaway_received = true
      []
    }
    // A client cannot push: PUSH_PROMISE is a server-to-client frame, and a connection
    // that receives one is speaking to a peer that is not playing the protocol
    // (RFC 9113 §6.6).
    PushPromise(..) =>
      raise @h2.ConnFault(
        code=@http2.error_protocol_error,
        why="PUSH_PROMISE from a client",
      )
    @http2.Priority(..) | Unknown(..) => []
  }
}

///|
/// HPACK-decode this stream's accumulated header block, pull out `:path`, and build
/// the call context (surfaced metadata + parsed `grpc-timeout` deadline).
fn H2Server::complete_headers(
  self : H2Server,
  s : SrvStream,
) -> Unit raise @h2.Fault {
  // §4.3: a field block that will not decode leaves the HPACK context unusable for
  // every later block on the connection, so it is fatal to the connection, not to
  // this stream.
  let headers = self.decoder.decode(s.header_block.to_bytes()) catch {
    e =>
      raise @h2.ConnFault(
        code=@http2.error_compression_error,
        why=Show::to_string(e),
      )
  }
  s.path = match header_value(headers, b":path") {
    Some(p) => @utf8.decode_lossy(p)
    None => ""
  }
  s.headers_complete = true
  s.in_headers = false
  // Not a gRPC request at all: it is answered on the spot with an HTTP status, and no
  // handler is ever resolved for it.
  if request_reject(headers) is Some((http, code, why)) {
    s.http_status = http
    s.status_code = code
    s.status_message = why
    s.trailers_only = true
    s.started = true
    s.response_ended = true
    return
  }
  let metadata : Array[@header.Header] = []
  for h in headers {
    if !@h2.is_reserved_header(h.name) {
      // A `-bin` metadata value arrives base64-encoded; surface the raw bytes.
      metadata.push({
        name: h.name,
        value: @wire.metadata_value_from_wire(h.name, h.value),
      })
    }
  }
  let deadline = match header_value(headers, b"grpc-timeout") {
    Some(v) => Some(@stream.parse_grpc_timeout(v)) catch { _ => None }
    None => None
  }
  s.deadline_at = match deadline {
    Some(d) => Some((self.clock)() + d.to_int64())
    None => None
  }
  s.req_encoding = match header_value(headers, b"grpc-encoding") {
    Some(v) => v
    None => b""
  }
  s.accept_encodings = match header_value(headers, b"grpc-accept-encoding") {
    Some(v) => v
    None => b""
  }
  s.resp_encoding = @wire.negotiated(self.encoding, s.accept_encodings[:])
  s.ctx = {
    path: s.path,
    metadata,
    deadline_millis: deadline,
    resp_headers: [],
    resp_trailers: [],
    status_fail: None,
    error_details: [],
    di_scope: None,
  }
  match self.stats {
    Some(h) => {
      (h.rpc)(@wire.RpcStats::Begin(path=s.path, name=method_name(s.path)))
      (h.rpc)(@wire.RpcStats::InHeader(metadata~))
    }
    None => ()
  }
}

///|
/// Advance a stream after new frames: resolve its handler, route any newly
/// completed request messages to it (streaming replies flow out as they are
/// produced), finalize once the client half-closes, and emit whatever the send
/// windows now permit. Idempotent — safe to call after every frame.
fn H2Server::advance(
  self : H2Server,
  s : SrvStream,
) -> Array[@http2.Frame] raise @h2.Fault {
  if !s.headers_complete {
    return []
  }
  if !s.started {
    s.started = true
    match self.handlers.get(s.path) {
      Some(Bidi(factory)) => s.bidi = Some(factory(s.ctx))
      Some(_) => ()
      None => {
        s.trailers_only = true
        s.status_code = @wire.Status::code(Unimplemented)
        s.status_message = "method not found"
        s.response_ended = true
      }
    }
  }
  // The call ran out of time before this frame arrived, so whatever it carries is for a
  // call that is already over.
  if !s.trailers_sent && self.past_deadline(s) {
    return self.expire(s)
  }
  if !s.trailers_only {
    drain_messages(self, s, max=self.max_recv)
    // A compressed request under an encoding we do not decode ends the call with
    // UNIMPLEMENTED (gRPC's answer for an unsupported message-encoding), rather than
    // running the handler over misread bytes.
    if s.compressed_unsupported && !s.response_ended {
      s.trailers_only = true
      s.status_code = @wire.Status::code(Unimplemented)
      s.status_message = "grpc-encoding not supported; server accepts " +
        @wire.accept_encodings
      s.response_ended = true
      return self.produce(s)
    }
    // A request message longer than the receive cap ends the call rather than trusting
    // the declared length (gRPC's RESOURCE_EXHAUSTED for an over-size message).
    if s.oversize && !s.response_ended {
      s.trailers_only = true
      s.status_code = @wire.Status::code(ResourceExhausted)
      s.status_message = "received message larger than max"
      s.response_ended = true
      return self.produce(s)
    }
    match self.handlers.get(s.path) {
      Some(Bidi(_)) => {
        let batch : Array[Bytes] = []
        while s.bidi_processed < s.req_msgs.length() {
          batch.push(s.req_msgs[s.bidi_processed])
          s.bidi_processed = s.bidi_processed + 1
        }
        if batch.length() > 0 {
          for
            r in self.invoke(
              s.path,
              s.ctx,
              s.bidi,
              self.handlers[s.path],
              batch,
              all=false,
            ) {
            self.enqueue(s, r)
          }
        }
      }
      _ => ()
    }
    if s.end_stream_recv && !s.finalized {
      s.finalized = true
      self.finalize(s)
      // The handler had the whole call to itself and may have spent more of it than the
      // deadline allowed; its reply is no more sendable than one produced after a tick.
      if self.past_deadline(s) {
        return self.expire(s)
      }
    }
  }
  self.produce(s)
}

///|
/// Append a reply message to the stream's outbound buffer, length-prefixed, and
/// mark that a normal response has begun (so its initial HEADERS get sent).
fn H2Server::enqueue(self : H2Server, s : SrvStream, msg : Bytes) -> Unit {
  if msg.length() > self.max_send {
    // A reply too large to send is the call's own failure: answering with it would break
    // the caller's own limit, and truncating it would be a lie.
    if !s.headers_sent {
      s.trailers_only = true
      s.status_code = @wire.Status::code(ResourceExhausted)
      s.status_message = "response larger than max"
    }
    s.started_response = true
    s.response_ended = true
    return
  }
  if !s.stats_header {
    match self.stats {
      Some(h) => (h.rpc)(@wire.RpcStats::OutHeader(metadata=s.ctx.resp_headers))
      None => ()
    }
    s.stats_header = true
  }
  match self.stats {
    Some(h) => (h.rpc)(@wire.RpcStats::OutPayload(length=msg.length()))
    None => ()
  }
  match s.resp_encoding {
    @wire.Encoding::Identity => s.out = s.out + @wire.encode_message(msg)
    encoding => {
      // The compression flag on the frame is what tells the caller this body is
      // compressed; the encoding itself was named once, in the response headers.
      let body = encoding.encode(msg[:])
      s.out = s.out + @wire.encode_message(body, compressed=true)
    }
  }
  s.started_response = true
}

///|
/// Run a call's handler through the interceptor chain and hand back its replies. A
/// bidirectional call's messages arrive over time, so `all` says whether this is the
/// half-close batch — the one where the other three kinds, and a bidi handler's `on_end`,
/// produce their answers — and a bidi batch that is not collects its replies as it goes.
fn H2Server::invoke(
  self : H2Server,
  path : String,
  ctx : @stream.RpcContext,
  bidi : @stream.BidiHandler?,
  handler : @stream.Handler,
  requests : Array[Bytes],
  all~ : Bool,
) -> Array[Bytes] {
  let info = handler.info(path)
  match handler {
    Unary(h) =>
      if all {
        self.intercepted(info, ctx, requests, reqs => {
          let request = if reqs.length() > 0 { reqs[0] } else { b"" }
          [h(ctx, request)]
        })
      } else {
        []
      }
    ServerStreaming(h) =>
      if all {
        self.intercepted(info, ctx, requests, reqs => {
          let request = if reqs.length() > 0 { reqs[0] } else { b"" }
          h(ctx, request)
        })
      } else {
        []
      }
    ClientStreaming(h) =>
      if all {
        self.intercepted(info, ctx, requests, reqs => [h(ctx, reqs)])
      } else {
        []
      }
    Bidi(_) =>
      match bidi {
        Some(bh) =>
          self.intercepted(info, ctx, requests, reqs => {
            let out : Array[Bytes] = []
            for m in reqs {
              for r in (bh.on_message)(m) {
                out.push(r)
              }
            }
            if all {
              for r in (bh.on_end)() {
                out.push(r)
              }
            }
            out
          })
        None => []
      }
    // A pushed handler answers through the responder it is given, not with a return
    // value, so it never comes through here.
    Pushed(_) => []
  }
}

///|
/// Hand a finished call to the driver instead of running it here. The engine is pure and
/// synchronous, so it cannot await a handler — and running one inline is what holds up
/// every other stream on the connection. A concurrent server queues the call, the driver
/// runs it on a task of its own, and the replies come back through `push` and `end`.
fn H2Server::queue(self : H2Server, s : SrvStream) -> Unit {
  let handler = match self.handlers.get(s.path) {
    Some(handler) => handler
    None => return
  }
  let path = s.path
  let ctx = s.ctx
  let bidi = s.bidi
  let requests : Array[Bytes] = []
  for i = s.bidi_processed; i < s.req_msgs.length(); i = i + 1 {
    requests.push(s.req_msgs[i])
  }
  let run : async (@stream.RpcContext, Array[Bytes], @stream.Responder) -> Unit = (
    ctx,
    messages,
    out,
  ) => {
    match handler {
      Pushed(h) => h(ctx, messages, out)
      _ => {
        let replies = self.invoke(path, ctx, bidi, handler, messages, all=true)
        // A handler that ended the call through its context sends no body: the status is
        // the whole response, and pushing a reply first would commit the call.
        if ctx.status_fail is None && replies.length() > 0 {
          (out.send)(replies)
        }
        (out.finish)()
      }
    }
  }
  self.calls.push({ id: s.id, ctx, requests, run, })
}

///|
/// Run the resolved handler at half-close, enqueue its reply message(s), and mark
/// the response body complete so the trailers follow once the body drains. A concurrent
/// server queues the call for the driver instead, and the stream stays open until the
/// driver's answer comes back through `push` and `end`.
fn H2Server::finalize(self : H2Server, s : SrvStream) -> Unit {
  match self.handlers.get(s.path) {
    Some(@stream.Pushed(_)) =>
      if self.concurrent {
        self.queue(s)
        return
      } else {
        // No driver to await it: answering UNIMPLEMENTED is honest, where running it
        // inline would hold the connection until the handler chose to finish.
        s.trailers_only = true
        s.status_code = @wire.Status::code(Unimplemented)
        s.status_message = "a pushed handler needs a concurrent server"
        s.started_response = true
        s.response_ended = true
        return
      }
    Some(@stream.Bidi(_) as handler) => {
      // A bidirectional call is answered by a live object as its messages arrive, so it
      // stays on the engine's own thread even when everything else is dispatched: there
      // is no request-stream abstraction to hand a task. It has already answered what
      // arrived before the half-close, so only the last batch is left, plus `on_end`.
      let rest : Array[Bytes] = []
      for i = s.bidi_processed; i < s.req_msgs.length(); i = i + 1 {
        rest.push(s.req_msgs[i])
      }
      s.bidi_processed = s.req_msgs.length()
      self.deliver(
        s,
        self.invoke(s.path, s.ctx, s.bidi, handler, rest, all=true),
      )
    }
    Some(handler) =>
      if self.concurrent {
        self.queue(s)
        return
      } else {
        self.deliver(
          s,
          self.invoke(s.path, s.ctx, s.bidi, handler, s.req_msgs, all=true),
        )
      }
    None => ()
  }
  s.started_response = true
  s.response_ended = true
}

///|
/// Enqueue a handler's reply messages, unless the handler ended the call with a
/// non-OK status via `ctx.fail` — then set that status and drop the replies (a
/// non-OK gRPC response carries no message body).
fn H2Server::deliver(
  self : H2Server,
  s : SrvStream,
  replies : Array[Bytes],
) -> Unit {
  match s.ctx.status_fail {
    Some((code, message)) => {
      s.status_code = code
      s.status_message = message
      // Nothing has been written yet ⇒ trailers-only; otherwise the status rides
      // the closing trailers after whatever was already sent.
      if !s.started_response {
        s.trailers_only = true
      }
    }
    None =>
      for r in replies {
        self.enqueue(s, r)
      }
  }
}

///|
/// Encode a header block, first telling the peer about a dynamic table size it asked for:
/// HPACK lets an encoder shrink its table, but only if the next block says so before the
/// table is used, or the decoder's table and ours disagree for good (RFC 7541 §6.3).
fn H2Server::encode_block(
  self : H2Server,
  headers : Array[@header.Header],
) -> Bytes {
  let lead = match self.size_update {
    Some(n) => {
      self.size_update = None
      @hpack.size_update(n)
    }
    None => b""
  }
  lead + self.encoder.encode(headers)
}

///|
/// Emit the frames a stream can send right now: the response HEADERS once a normal
/// response has begun, as much buffered DATA as the connection and stream send
/// windows and `remote_max_frame` allow, then the trailer HEADERS carrying
/// `grpc-status` once the body is fully drained. The trailers-only UNIMPLEMENTED
/// path is a single END_STREAM HEADERS with no DATA.
fn H2Server::produce(
  self : H2Server,
  s : SrvStream,
) -> Array[@http2.Frame] raise @h2.Fault {
  let frames : Array[@http2.Frame] = []
  if s.trailers_only {
    if !s.trailers_sent {
      let tr : Array[@header.Header] = [
        { name: b":status", value: @utf8.encode(s.http_status.to_string()), },
        { name: b"content-type", value: b"application/grpc", },
        {
          name: b"grpc-accept-encoding",
          value: @utf8.encode(@wire.accept_encodings),
        },
        {
          name: b"grpc-status",
          value: @utf8.encode(s.status_code.to_string()),
        },
        { name: b"grpc-message", value: percent_encode(s.status_message), },
      ]
      if s.status_code != 0 {
        tr.push({
          name: b"grpc-status-details-bin",
          value: @base64.encode_bytes(
            encode_status_details(
              s.status_code,
              s.status_message,
              s.ctx.error_details,
            ),
          ),
        })
      }
      // Trailers-Only is the trailers, custom metadata included (gRPC
      // PROTOCOL-HTTP2): a pushback or an error code the application set must not
      // vanish because the call failed before answering.
      for h in s.ctx.resp_trailers {
        tr.push({
          name: h.name,
          value: @wire.metadata_value_to_wire(h.name, h.value),
        })
      }
      match self.stats {
        Some(h) => {
          (h.rpc)(@wire.RpcStats::OutTrailer(metadata=s.ctx.resp_trailers))
          (h.rpc)(
            @wire.RpcStats::End(
              status=@wire.Status::of(s.status_code),
              message=s.status_message,
            ),
          )
        }
        None => ()
      }
      let block = self.encode_block(tr)
      for f in emit_header_frames(s.id, block, true, self.remote_max_frame) {
        frames.push(f)
      }
      s.state = send_event(s, Headers(end_stream=true))
      s.trailers_sent = true
    }
    return frames
  }
  if s.started_response && !s.headers_sent {
    let headers : Array[@header.Header] = [
      { name: b":status", value: b"200", },
      { name: b"content-type", value: b"application/grpc", },
      { name: b"grpc-encoding", value: @utf8.encode(s.resp_encoding.code()), },
      {
        name: b"grpc-accept-encoding",
        value: @utf8.encode(@wire.accept_encodings),
      },
    ]
    for h in s.ctx.resp_headers {
      headers.push({
        name: h.name,
        value: @wire.metadata_value_to_wire(h.name, h.value),
      })
    }
    let block = self.encode_block(headers)
    for f in emit_header_frames(s.id, block, false, self.remote_max_frame) {
      frames.push(f)
    }
    s.state = send_event(s, Headers(end_stream=false))
    s.headers_sent = true
  }
  while s.out_off < s.out.length() {
    let remaining = s.out.length() - s.out_off
    let budget = @cmp.minimum(
      @cmp.minimum(self.conn_send_window, s.send_window),
      self.remote_max_frame,
    )
    if budget <= 0 {
      break
    }
    let n = if remaining < budget { remaining } else { budget }
    let chunk = s.out[s.out_off:s.out_off + n].to_owned()
    s.out_off = s.out_off + n
    self.conn_send_window = self.conn_send_window - n
    s.send_window = s.send_window - n
    frames.push(Data(stream_id=s.id, data=chunk, end_stream=false, padding=0))
  }
  if s.response_ended &&
    s.out_off >= s.out.length() &&
    s.headers_sent &&
    !s.trailers_sent {
    let trailers : Array[@header.Header] = [
      { name: b"grpc-status", value: @utf8.encode(s.status_code.to_string()), },
    ]
    // A non-OK status that surfaced after the body already started rides the closing
    // trailers together with its message.
    if s.status_code != 0 && s.status_message != "" {
      trailers.push({
        name: b"grpc-message",
        value: percent_encode(s.status_message),
      })
    }
    if s.status_code != 0 {
      trailers.push({
        name: b"grpc-status-details-bin",
        value: @base64.encode_bytes(
          encode_status_details(
            s.status_code,
            s.status_message,
            s.ctx.error_details,
          ),
        ),
      })
    }
    for h in s.ctx.resp_trailers {
      trailers.push({
        name: h.name,
        value: @wire.metadata_value_to_wire(h.name, h.value),
      })
    }
    match self.stats {
      Some(h) => {
        (h.rpc)(@wire.RpcStats::OutTrailer(metadata=s.ctx.resp_trailers))
        (h.rpc)(
          @wire.RpcStats::End(
            status=@wire.Status::of(s.status_code),
            message=s.status_message,
          ),
        )
      }
      None => ()
    }
    let block = self.encode_block(trailers)
    // Split like every other header block: a block over the peer's MAX_FRAME_SIZE is
    // a FRAME_SIZE_ERROR at the far end, and rich error details make trailers the
    // block most likely to get there.
    for f in emit_header_frames(s.id, block, true, self.remote_max_frame) {
      frames.push(f)
    }
    s.state = send_event(s, Headers(end_stream=true))
    s.trailers_sent = true
    // Trailers close the stream, so its buffers will not be read again. The entry
    // itself stays — callers still ask a finished stream for its state — but a
    // long-lived connection would otherwise hold one full request and response body
    // per RPC it has ever served.
    s.header_block.reset()
    s.data.reset()
    s.req_msgs.clear()
    s.out = b""
    s.out_off = 0
  }
  frames
}

///|
/// Pump every stream that has started but not finished sending (after a
/// connection-level WINDOW_UPDATE lifts back-pressure on all of them at once).
fn H2Server::pump_all(self : H2Server) -> Array[@http2.Frame] raise @h2.Fault {
  let frames : Array[@http2.Frame] = []
  for _, s in self.streams {
    // A stream we reset, or the peer did, sends nothing more — asking it to would be
    // a send from `Closed`, i.e. our own state machine refusing us.
    if s.started && !s.trailers_sent && !(s.state is Closed) {
      for f in self.flush(s) {
        frames.push(f)
      }
    }
  }
  frames
}

///|
/// The highest client stream id this connection has opened, which is what a GOAWAY
/// has to name so the peer knows which of its streams were accepted.
pub fn H2Server::highest_stream(self : H2Server) -> Int32 {
  self.last_client_stream
}

///|
/// How many streams are still running: the ones RFC 9113 §5.1.2 counts against
/// `SETTINGS_MAX_CONCURRENT_STREAMS`, which is `open` and both `half-closed` states. A
/// graceful shutdown waits for this to reach zero before closing the connection.
/// Finished streams stay in the map with their state but are not counted, and neither
/// is one the engine only knows of because a WINDOW_UPDATE named it — that stream was
/// never opened, so it holds nothing and occupies no slot.
pub fn H2Server::active_streams(self : H2Server) -> Int32 {
  let mut n = 0
  for _id, s in self.streams {
    match s.state {
      Open | HalfClosedLocal | HalfClosedRemote => n = n + 1
      _ => ()
    }
  }
  n
}

///|
/// The lifecycle state of stream `id`, or `Idle` if the engine has never seen it.
pub fn H2Server::stream_state(
  self : H2Server,
  id : Int32,
) -> @stream.StreamState {
  match self.streams.get(id) {
    Some(s) => s.state
    None => Idle
  }
}

///|
pub impl @stream.Registrar for H2Server with fn register_handler(
  self,
  path,
  handler,
) {
  self.handlers[path] = handler
}
