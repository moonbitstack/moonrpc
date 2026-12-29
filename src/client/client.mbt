// The pure client-side HTTP/2 protocol engine — the transport-independent core of
// a gRPC Channel, symmetric to `H2Server`. It allocates client stream ids, builds
// request HEADERS (HPACK-encoded) and length-prefixed DATA honouring the send
// windows, and turns the response frames back into `(:status, grpc-status, initial
// metadata, reply messages, trailers)`. No sockets and no async: `feed` is a total
// function over frames, so the whole client path runs in-memory on every backend;
// the `Channel` driver in `net/` only pumps bytes.

///|
/// One client-side call: its stream id, the request side (the length-prefixed
/// request body still to send, the send window, and whether the request has been
/// half-closed), and the response side (the accumulating DATA with a cursor over
/// the messages already pulled out, the recv window, the captured `:status` and
/// `grpc-status`, and the response initial and trailing metadata).
pub(all) struct ClientCall {
  id : Int32
  path : Bytes
  authority : Bytes
  metadata : Array[@header.Header]
  timeout : Bytes?
  mut out : Bytes
  mut out_off : Int32
  mut req_ended : Bool
  mut req_headers_sent : Bool
  mut req_fin_sent : Bool
  mut send_window : Int32
  data : Buffer
  mut data_off : Int32
  mut messages : Array[Bytes]
  mut recv_window : Int32
  mut status : Bytes
  mut grpc_status : Int32?
  // The peer's `grpc-message` (percent-decoded); empty when none was sent.
  mut grpc_message : String
  // The response's `grpc-encoding` (empty = identity). A reply message with the
  // compression flag set under `gzip` is inflated before it reaches the caller.
  mut resp_encoding : Bytes
  resp_headers : Array[@header.Header]
  resp_trailers : Array[@header.Header]
  mut headers_seen : Bool
  // A response header block (initial metadata or trailers) split across HEADERS +
  // CONTINUATION is accumulated here and decoded only once END_HEADERS arrives, since
  // the HPACK decoder is stateful and must see each complete block exactly once.
  header_block : Buffer
  mut in_headers : Bool
  mut pending_end_stream : Bool
  // A reply message could not be decompressed (or arrived under an unsupported
  // encoding). The call fails INTERNAL and a later trailer `grpc-status` must not
  // overwrite that back to OK.
  mut decode_failed : Bool
  // The server library refused this stream, or a GOAWAY names a last-processed id
  // below it: the application never saw the call (A6's third failure case).
  mut unprocessed : Bool
  // Response-Headers arrived ahead of the trailers (A6's committed call).
  mut committed : Bool
  mut done : Bool
  // Whether this call's end has already been reported to the stats handler, so a
  // second `reply` does not report it again.
  mut stats_ended : Bool
}

///|
fn ClientCall::new(
  id : Int32,
  path : Bytes,
  authority : Bytes,
  metadata : Array[@header.Header],
  timeout : Bytes?,
  send_window : Int32,
) -> ClientCall {
  {
    id,
    path,
    authority,
    metadata,
    timeout,
    out: b"",
    out_off: 0,
    req_ended: false,
    req_headers_sent: false,
    req_fin_sent: false,
    send_window,
    data: Buffer(),
    data_off: 0,
    messages: [],
    recv_window: @wire.default_window_size,
    status: b"",
    grpc_status: None,
    grpc_message: "",
    resp_encoding: b"",
    resp_headers: [],
    resp_trailers: [],
    headers_seen: false,
    header_block: Buffer(),
    in_headers: false,
    pending_end_stream: false,
    decode_failed: false,
    unprocessed: false,
    committed: false,
    done: false,
    stats_ended: false,
  }
}

///|
/// The completed result of a call: the HTTP `:status`, the numeric `grpc-status`
/// (`-1` if the peer never sent one), the response initial metadata, the reply
/// messages in order, and the trailing metadata. A Trailers-Only response has no
/// initial metadata: what it carries is trailers.
///
/// `committed` says Response-Headers arrived before the trailers, so the server had
/// started answering and A6 never retries the call. `unprocessed` says the server
/// refused the stream or a GOAWAY showed it was never handled, so it is safe to send
/// again.
pub(all) struct CallReply {
  status : Bytes
  grpc_status : Int32
  grpc_message : String
  headers : Array[@header.Header]
  messages : Array[Bytes]
  trailers : Array[@header.Header]
  committed : Bool
  unprocessed : Bool
}

///|
/// The client side of one HTTP/2 connection: the HPACK codec pair (stateful across
/// every call on the connection), the live calls keyed by stream id, the next
/// odd stream id to allocate (§5.1.1), and the connection-level flow-control state
/// bounded by the peer's SETTINGS.
pub struct H2Client {
  encoder : @hpack.Encoder
  decoder : @hpack.Decoder
  calls : Map[Int32, ClientCall]
  mut next_id : Int32
  mut conn_send_window : Int32
  mut conn_recv_window : Int32
  mut remote_initial_window : Int32
  mut remote_max_frame : Int32
  mut goaway_received : Bool
  // The peer's last processed stream id from its GOAWAY (RFC 7540 §6.8): calls above
  // it were never seen by the server, so they are safe to re-issue on a fresh
  // connection. Mirrors `H2Server::last_client_stream`.
  mut goaway_last_stream_id : Int32
  // What this client compresses request messages with, and what it names in
  // `grpc-encoding`. Identity by default.
  mut encoding : @wire.Encoding
  // What goes in `user-agent`: the library, and a caller's own application name if it sets
  // one, as gRPC's own clients do.
  mut user_agent : Bytes
  // The largest message this client will accept, and the largest it will send.
  mut max_recv : Int32
  mut max_send : Int32
  // Where this connection reports call and connection events, once a caller sets one.
  mut stats : @wire.StatsHandler?
  // A dynamic table size the peer asked for that has not been announced in a header block
  // yet: HPACK requires the encoder to say the new size before it uses it (RFC 7541 §6.3).
  mut size_update : Int32?
  // @header.Header blocks arriving for streams this client no longer tracks. They still
  // have to reach the decoder — HPACK's table is per-connection — so they are
  // accumulated here and dropped once complete.
  orphan_blocks : Map[Int32, @buffer.Buffer]
}

///|
/// A request header block as HEADERS plus as many CONTINUATION frames as the peer's
/// `SETTINGS_MAX_FRAME_SIZE` requires. Mirrors the server's `emit_header_frames`;
/// both exist because a field block is one logical unit that the framing layer has
/// to cut up, and a peer treats an oversized frame as a connection error.
fn emit_request_header_frames(
  stream_id : Int32,
  block : Bytes,
  end_stream : Bool,
  max_frame_in : Int32,
) -> Array[@http2.Frame] {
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
    let end = if off + max_frame < block.length() {
      off + max_frame
    } else {
      block.length()
    }
    frames.push(
      Continuation(
        stream_id~,
        fragment=block[off:end].to_owned(),
        end_headers=end == block.length(),
      ),
    )
    off = end
  }
  frames
}

///|
/// A fresh client engine with no live calls. The first call takes stream id 1.
pub fn H2Client::new() -> H2Client {
  {
    encoder: @hpack.Encoder::new(),
    decoder: @hpack.Decoder::new(),
    calls: Map([]),
    next_id: 1,
    conn_send_window: @wire.default_window_size,
    conn_recv_window: @wire.default_window_size,
    remote_initial_window: @wire.default_window_size,
    remote_max_frame: @wire.default_max_frame_size,
    goaway_received: false,
    goaway_last_stream_id: 0,
    encoding: @wire.Encoding::Identity,
    user_agent: @utf8.encode(user_agent),
    max_recv: @wire.max_message_size,
    max_send: @wire.max_message_size,
    stats: None,
    size_update: None,
    orphan_blocks: Map([]),
  }
}

///|
/// What this client calls itself in `user-agent` unless told otherwise: the library and the
/// version this source is, which is what a server's access log wants to know.
pub let user_agent : String = "moonrpc/0.21.10"

///|
/// The client's opening frames (RFC 7540 §3.5): a SETTINGS frame disabling server
/// push. Written right after the 24-octet connection @http2.preface bytes, before any
/// request.
pub fn H2Client::preface(self : H2Client) -> Array[@http2.Frame] {
  ignore(self)
  [Settings(params=[(@http2.settings_enable_push, 0)], ack=false)]
}

///|
/// Compress request messages with `encoding`, and name it in `grpc-encoding`. Replies are
/// decoded in whatever encoding the server names, whichever this is.
pub fn H2Client::set_encoding(
  self : H2Client,
  encoding : @wire.Encoding,
) -> Unit {
  self.encoding = encoding
}

///|
/// What this client calls itself in `user-agent` — `moonrpc/<version>` unless a caller has
/// an application name of its own to add.
pub fn H2Client::set_user_agent(self : H2Client, user_agent : String) -> Unit {
  self.user_agent = @utf8.encode(user_agent)
}

///|
/// Report every call on this connection to `handler`, as grpc-go's `stats.Handler`
/// receives them: begin, each header and payload that moves, and how the call ended.
pub fn H2Client::set_stats_handler(
  self : H2Client,
  handler : @wire.StatsHandler,
) -> Unit {
  self.stats = Some(handler)
}

///|
/// The method part of a `/pkg.Service/Method` path.
fn method_of(path : String) -> String {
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
/// Cap the messages this client will accept and send, in octets. A larger incoming message
/// ends its call with RESOURCE_EXHAUSTED rather than pinning the memory it declares; a
/// larger outgoing one raises `Refused` from `send` instead of going out.
pub fn H2Client::set_max_message_size(
  self : H2Client,
  recv~ : Int32 = @wire.max_message_size,
  send~ : Int32 = @wire.max_message_size,
) -> Unit {
  self.max_recv = recv
  self.max_send = send
}

///|
/// Open a new call on this connection for `path` (`/pkg.Service/Method`), returning
/// its freshly allocated stream id. `metadata` is sent as custom request HEADERS;
/// `timeout_millis`, when set, becomes the `grpc-timeout` header. The request body
/// is added with `send` and half-closed with `close_send`.
pub fn H2Client::open(
  self : H2Client,
  path : String,
  metadata~ : Array[@header.Header] = [],
  authority~ : String = "127.0.0.1",
  timeout_millis? : Int32,
) -> Int32 {
  // A draining connection (the peer sent GOAWAY) starts no new stream: it would race
  // the shutdown and never be processed. Refuse with the reserved stream id 0 (§5.1.1,
  // never a real call) so no HEADERS leave and no id is consumed; the caller surfaces
  // this as UNAVAILABLE (the client's unusable-transport status, `unavailable_reply`).
  if self.goaway_received {
    return 0
  }
  let id = self.next_id
  self.next_id = self.next_id + 2
  let timeout = match timeout_millis {
    Some(ms) => Some(encode_grpc_timeout(ms))
    None => None
  }
  let call = ClientCall::new(
    id,
    @utf8.encode(path),
    @utf8.encode(authority),
    metadata,
    timeout,
    self.remote_initial_window,
  )
  self.calls[id] = call
  match self.stats {
    Some(h) => {
      (h.rpc)(@wire.RpcStats::Begin(path~, name=method_of(path)))
      (h.rpc)(@wire.RpcStats::OutHeader(metadata~))
    }
    None => ()
  }
  id
}
