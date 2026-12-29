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
