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

///|
/// Append one request `message` to a call and return the frames to write now (the
/// request HEADERS the first time, then as much length-prefixed DATA as the send
/// windows allow). Set `end` on the last message to half-close the request.
pub fn H2Client::send(
  self : H2Client,
  id : Int32,
  message : Bytes,
  end~ : Bool = false,
) -> Array[@http2.Frame] {
  match self.calls.get(id) {
    Some(c) => {
      match self.stats {
        Some(h) => (h.rpc)(@wire.RpcStats::OutPayload(length=message.length()))
        None => ()
      }
      match self.encoding {
        @wire.Encoding::Identity =>
          c.out = c.out + @wire.encode_message(message)
        encoding => {
          let body = encoding.encode(message[:])
          c.out = c.out + @wire.encode_message(body, compressed=true)
        }
      }
      if end {
        c.req_ended = true
      }
      self.produce_request(c)
    }
    None => []
  }
}

///|
/// Half-close the request side of a call (no more request messages) and return any
/// frames that completes — the trailing END_STREAM.
pub fn H2Client::close_send(self : H2Client, id : Int32) -> Array[@http2.Frame] {
  match self.calls.get(id) {
    Some(c) => {
      c.req_ended = true
      self.produce_request(c)
    }
    None => []
  }
}

///|
/// Open a unary call and return `(stream_id, frames_to_write)` in one step: the
/// request HEADERS and the single length-prefixed request message with END_STREAM.
pub fn H2Client::unary(
  self : H2Client,
  path : String,
  request : Bytes,
  metadata~ : Array[@header.Header] = [],
  authority~ : String = "127.0.0.1",
  timeout_millis? : Int32,
) -> (Int32, Array[@http2.Frame]) {
  let id = self.open(path, metadata~, authority~, timeout_millis?)
  (id, self.send(id, request, end=true))
}

///|
/// Encode a request header block, first telling the peer about a dynamic table size it
/// asked for: HPACK lets an encoder shrink its table, but only if the next block says so
/// before it is used (RFC 7541 §6.3), or the decoder's table and ours disagree for good.
fn H2Client::encode_block(
  self : H2Client,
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
/// Emit the request frames a call can send right now: the HEADERS once, then as
/// much buffered DATA as the connection and stream send windows and the peer's
/// max-frame size allow, the last frame carrying END_STREAM once the request is
/// half-closed. A half-close with an already-drained body emits an empty
/// END_STREAM DATA.
fn H2Client::produce_request(
  self : H2Client,
  c : ClientCall,
) -> Array[@http2.Frame] {
  let frames : Array[@http2.Frame] = []
  if !c.req_headers_sent {
    let headers : Array[@header.Header] = [
      { name: b":method", value: b"POST", },
      { name: b":scheme", value: b"http", },
      { name: b":path", value: c.path, },
      { name: b":authority", value: c.authority, },
      { name: b"te", value: b"trailers", },
      { name: b"content-type", value: b"application/grpc", },
      {
        name: b"grpc-accept-encoding",
        value: @utf8.encode(@wire.accept_encodings),
      },
      { name: b"user-agent", value: self.user_agent, },
    ]
    match self.encoding {
      @wire.Encoding::Identity => ()
      encoding =>
        headers.push({
          name: b"grpc-encoding",
          value: @utf8.encode(encoding.code()),
        })
    }
    match c.timeout {
      Some(t) => headers.push({ name: b"grpc-timeout", value: t, })
      None => ()
    }
    for h in c.metadata {
      // A `-bin` metadata value goes on the wire base64-encoded.
      headers.push({
        name: h.name,
        value: @wire.metadata_value_to_wire(h.name, h.value),
      })
    }
    let block = self.encode_block(headers)
    let end = c.req_ended && c.out.length() == 0
    // A request carrying more metadata than the peer's MAX_FRAME_SIZE has to go out
    // as HEADERS + CONTINUATION, or the peer answers FRAME_SIZE_ERROR.
    for f in emit_request_header_frames(c.id, block, end, self.remote_max_frame) {
      frames.push(f)
    }
    c.req_headers_sent = true
    if end {
      c.req_fin_sent = true
    }
  }
  while c.out_off < c.out.length() {
    let remaining = c.out.length() - c.out_off
    let budget = @cmp.minimum(
      @cmp.minimum(self.conn_send_window, c.send_window),
      self.remote_max_frame,
    )
    if budget <= 0 {
      break
    }
    let n = if remaining < budget { remaining } else { budget }
    let chunk = c.out[c.out_off:c.out_off + n].to_owned()
    c.out_off = c.out_off + n
    self.conn_send_window = self.conn_send_window - n
    c.send_window = c.send_window - n
    let last = c.out_off >= c.out.length() && c.req_ended
    if last {
      c.req_fin_sent = true
    }
    frames.push(Data(stream_id=c.id, data=chunk, end_stream=last, padding=0))
  }
  if c.req_ended && !c.req_fin_sent && c.out_off >= c.out.length() {
    c.req_fin_sent = true
    frames.push(Data(stream_id=c.id, data=b"", end_stream=true, padding=0))
  }
  frames
}

///|
/// Feed one decoded response frame to the engine, advancing all state and returning
/// the frames to write back (SETTINGS ack, PING pong, WINDOW_UPDATE replenishing a
/// receive window, and — once a WINDOW_UPDATE lifts back-pressure — any remaining
/// request DATA). Captures `:status`, `grpc-status`, response metadata, and the
/// reassembled reply messages.
pub fn H2Client::feed(
  self : H2Client,
  frame : @http2.Frame,
) -> Array[@http2.Frame] raise {
  match frame {
    Settings(params~, ack~) =>
      if ack {
        []
      } else {
        for p in params {
          self.apply_setting(p.0, p.1)
        }
        [Settings(params=[], ack=true)]
      }
    Ping(payload~, ack~) => if ack { [] } else { [Ping(payload~, ack=true)] }
    WindowUpdate(stream_id~, increment~) => {
      if stream_id == 0 {
        self.conn_send_window = @h2.add_window(self.conn_send_window, increment)
      } else {
        match self.calls.get(stream_id) {
          Some(c) => c.send_window = @h2.add_window(c.send_window, increment)
          None => ()
        }
      }
      self.pump_requests()
    }
    Headers(stream_id~, fragment~, end_stream~, end_headers~, ..) => {
      match self.calls.get(stream_id) {
        Some(c) => {
          // Start a new header block; END_STREAM rides the HEADERS frame, so remember
          // it to apply once the block (which may continue across CONTINUATION) ends.
          c.header_block.write_bytesview(fragment)
          @h2.guard_header_size(c.header_block)
          c.pending_end_stream = end_stream
          if end_headers {
            self.deliver_headers(c)
          } else {
            c.in_headers = true
          }
        }
        // A block for a stream we no longer track — trailers racing a release, or a
        // stream we reset — still has to go through the decoder. HPACK state is
        // per-connection: skipping one block desynchronises the table and every
        // later call on this connection decodes garbage.
        None => self.drain_orphan_block(stream_id, fragment, end_headers)
      }
      []
    }
    Continuation(stream_id~, fragment~, end_headers~) =>
      match self.calls.get(stream_id) {
        Some(c) => {
          if c.in_headers {
            c.header_block.write_bytesview(fragment)
            @h2.guard_header_size(c.header_block)
            if end_headers {
              self.deliver_headers(c)
            }
          }
          []
        }
        None => {
          self.drain_orphan_block(stream_id, fragment, end_headers)
          []
        }
      }
    Data(stream_id~, data~, end_stream~, padding~) =>
      match self.calls.get(stream_id) {
        Some(c) => {
          let flow = data.length() + padding + (if padding > 0 { 1 } else { 0 })
          self.conn_recv_window = self.conn_recv_window - flow
          c.recv_window = c.recv_window - flow
          c.data.write_bytesview(data)
          drain_call_messages(c, self.stats)
          if end_stream {
            c.done = true
          }
          self.replenish(c)
        }
        None => []
      }
    RstStream(stream_id~, error_code~) => {
      match self.calls.get(stream_id) {
        Some(c) => {
          c.done = true
          // A reset ends the call with no trailers, so the only thing left to build a
          // status from is the HTTP/2 error code. A `grpc-status` that already arrived
          // is the server's own word and outranks it.
          if c.grpc_status is None {
            c.grpc_status = Some(@wire.Status::from_h2_error(error_code).code())
          }
          if error_code == @http2.error_refused_stream {
            c.unprocessed = true
          }
        }
        None => ()
      }
      []
    }
    GoAway(last_stream_id~, ..) => {
      // The peer is draining (RFC 7540 §6.8): remember it so `open` refuses new
      // streams, and mark every in-flight call above its last processed id unprocessed:
      // the server never saw those, so sending them again is safe (gRPC A6).
      self.goaway_received = true
      self.goaway_last_stream_id = last_stream_id
      for _, c in self.calls {
        if c.id > last_stream_id {
          c.unprocessed = true
        }
      }
      []
    }
    @http2.Priority(..) | PushPromise(..) | Unknown(..) => []
  }
}

///|
/// Accumulate a header block for a stream this client no longer tracks, and decode
/// it once complete. The result is thrown away — nobody is waiting for it — but the
/// decode itself is mandatory: HPACK's table is connection-wide, so a block that is
/// never fed leaves our decoder disagreeing with the peer's encoder for good.
fn H2Client::drain_orphan_block(
  self : H2Client,
  stream_id : Int32,
  fragment : Bytes,
  end_headers : Bool,
) -> Unit raise {
  let buf = match self.orphan_blocks.get(stream_id) {
    Some(b) => b
    None => {
      let b = @buffer.Buffer()
      self.orphan_blocks[stream_id] = b
      b
    }
  }
  buf.write_bytesview(fragment)
  @h2.guard_header_size(buf)
  if end_headers {
    let _ = self.decoder.decode(buf.to_bytes())
    self.orphan_blocks.remove(stream_id)
  }
}

///|
/// Decode this call's now-complete response header block (HPACK is stateful, so a
/// block spanning HEADERS + CONTINUATION is decoded exactly once, here). The first
/// completed block is initial metadata; a later one is trailers. Applies the
/// END_STREAM the initiating HEADERS carried.
fn H2Client::deliver_headers(self : H2Client, c : ClientCall) -> Unit raise {
  let headers = self.decoder.decode(c.header_block.to_bytes())
  let initial = !c.headers_seen && !c.pending_end_stream
  if initial {
    c.committed = true
  }
  for h in headers {
    if h.name == b":status" {
      c.status = h.value
    } else if h.name == b"grpc-status" {
      c.grpc_status = Some(ascii_bytes_to_int(h.value))
    } else if h.name == b"grpc-message" {
      c.grpc_message = percent_decode(h.value)
    } else if h.name == b"grpc-encoding" {
      c.resp_encoding = h.value
    } else if initial {
      // A `-bin` metadata value arrives base64-encoded; surface raw bytes.
      if !@h2.is_reserved_header(h.name) {
        c.resp_headers.push({
          name: h.name,
          value: @wire.metadata_value_from_wire(h.name, h.value),
        })
      }
    } else {
      c.resp_trailers.push({
        name: h.name,
        value: @wire.metadata_value_from_wire(h.name, h.value),
      })
    }
  }
  match self.stats {
    Some(h) =>
      if initial {
        (h.rpc)(@wire.RpcStats::InHeader(metadata=c.resp_headers))
      } else {
        (h.rpc)(@wire.RpcStats::InTrailer(metadata=c.resp_trailers))
      }
    None => ()
  }
  c.headers_seen = true
  c.header_block.reset()
  c.in_headers = false
  if c.pending_end_stream {
    c.done = true
  }
}

///|
/// Apply a peer SETTINGS parameter, mirroring the delta of a changed
/// `INITIAL_WINDOW_SIZE` onto every open call's send window (RFC 7540 §6.9.2).
fn H2Client::apply_setting(self : H2Client, id : Int32, value : Int32) -> Unit {
  if id == @http2.settings_initial_window_size {
    // Ignore an out-of-range window (RFC 7540 §6.5.2 caps it at 2^31-1) rather than
    // letting a negative value corrupt every call's send-window math.
    if value < 0 {
      return
    }
    let delta = value - self.remote_initial_window
    self.remote_initial_window = value
    for _, c in self.calls {
      c.send_window = @h2.add_window(c.send_window, delta)
    }
  } else if id == @http2.settings_max_frame_size {
    // Clamp to the RFC 7540 §6.5.2 range [2^14, 2^24-1].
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
/// Emit connection- and stream-level WINDOW_UPDATE frames when a receive window has
/// fallen below half the default, replenishing it to the default (RFC 7540 §6.9).
fn H2Client::replenish(self : H2Client, c : ClientCall) -> Array[@http2.Frame] {
  let frames : Array[@http2.Frame] = []
  let threshold = @wire.default_window_size / 2
  if self.conn_recv_window < threshold {
    let inc = @wire.default_window_size - self.conn_recv_window
    self.conn_recv_window = self.conn_recv_window + inc
    frames.push(WindowUpdate(stream_id=0, increment=inc))
  }
  if c.recv_window < threshold {
    let inc = @wire.default_window_size - c.recv_window
    c.recv_window = c.recv_window + inc
    frames.push(WindowUpdate(stream_id=c.id, increment=inc))
  }
  frames
}

///|
/// Continue any call whose request body is not fully sent after a WINDOW_UPDATE
/// lifted back-pressure.
fn H2Client::pump_requests(self : H2Client) -> Array[@http2.Frame] {
  let frames : Array[@http2.Frame] = []
  for _, c in self.calls {
    if c.req_headers_sent && !c.req_fin_sent {
      for f in self.produce_request(c) {
        frames.push(f)
      }
    }
  }
  frames
}

///|
/// Drop everything the engine still holds for a finished call: its buffered body,
/// messages, header block and trailers. The map is only ever inserted into otherwise,
/// so a long-lived connection would keep one full request and response per RPC it has
/// ever made, and every WINDOW_UPDATE and SETTINGS frame would walk that whole history.
/// An unknown or already-released id is a no-op.
pub fn H2Client::release(self : H2Client, id : Int32) -> Unit {
  self.calls.remove(id)
}

///|
/// Whether a call has fully completed (its response ended). An unknown id counts as
/// done so a driver loop terminates.
pub fn H2Client::is_done(self : H2Client, id : Int32) -> Bool {
  match self.calls.get(id) {
    Some(c) => c.done
    None => true
  }
}

///|
/// Whether the peer has sent GOAWAY; a draining connection opens no new stream, so
/// the driver picks a fresh one for further calls. Mirrors `H2Server::goaway_received`.
pub fn H2Client::goaway_received(self : H2Client) -> Bool {
  self.goaway_received
}

///|
/// The peer's last processed stream id from its GOAWAY (`0` if none was seen); a call
/// whose stream id is above it was never handled by the server.
pub fn H2Client::goaway_last_stream_id(self : H2Client) -> Int32 {
  self.goaway_last_stream_id
}

///|
/// Whether call `id` never reached the server's application: its stream was refused,
/// or its id is above the last one a GOAWAY says was processed (gRPC A6, RFC 9113
/// §6.8). Such a call is safe to send again. False for a call that may have been
/// processed.
pub fn H2Client::unprocessed(self : H2Client, id : Int32) -> Bool {
  match self.calls.get(id) {
    Some(c) => c.unprocessed
    None => false
  }
}

///|
/// The completed result of a call. Meaningful once `is_done` is true.
pub fn H2Client::reply(self : H2Client, id : Int32) -> CallReply {
  match self.calls.get(id) {
    Some(c) => {
      let grpc = if c.decode_failed {
        @wire.Status::code(Internal)
      } else {
        match c.grpc_status {
          Some(v) => v
          // No `grpc-status` anywhere. A non-200 `:status` is an HTTP-level refusal —
          // a proxy or a plain HTTP server — and carries the status itself; a 200 with
          // no trailer is a broken server, and `-1` keeps saying the peer never told us.
          None => {
            let http = ascii_bytes_to_int(c.status)
            if c.status.length() == 0 || http == 200 {
              -1
            } else {
              @wire.Status::from_http(http).code()
            }
          }
        }
      }
      if !c.stats_ended {
        match self.stats {
          Some(h) =>
            (h.rpc)(
              @wire.RpcStats::End(
                status=@wire.Status::of(grpc),
                message=c.grpc_message,
              ),
            )
          None => ()
        }
        c.stats_ended = true
      }
      {
        status: c.status,
        grpc_status: grpc,
        grpc_message: c.grpc_message,
        headers: c.resp_headers,
        messages: c.messages,
        trailers: c.resp_trailers,
        committed: c.committed,
        unprocessed: c.unprocessed,
      }
    }
    None =>
      {
        status: b"",
        grpc_status: -1,
        grpc_message: "",
        headers: [],
        messages: [],
        trailers: [],
        committed: false,
        unprocessed: false,
      }
  }
}

///|
/// Whether a call has reply messages buffered but not yet taken — for reading a streaming
/// response incrementally as it arrives, rather than all at once via `reply`.
pub fn H2Client::has_messages(self : H2Client, id : Int32) -> Bool {
  match self.calls.get(id) {
    Some(c) => c.messages.length() > 0
    None => false
  }
}

///|
/// Take every reply message received so far, clearing the call's buffer — the incremental
/// counterpart to `reply`, for a server- or bidi-streaming response read message by message.
pub fn H2Client::take_messages(self : H2Client, id : Int32) -> Array[Bytes] {
  match self.calls.get(id) {
    Some(c) => {
      let msgs = c.messages
      c.messages = []
      msgs
    }
    None => []
  }
}

///|
/// Pull every complete length-prefixed reply message now buffered on a call into
/// `messages`, advancing the read cursor; partial trailing bytes stay buffered.
fn drain_call_messages(c : ClientCall, stats : @wire.StatsHandler?) -> Unit {
  let all = c.data.to_bytes()
  let n = all.length()
  let mut off = c.data_off
  while n - off >= 5 {
    let compressed = all[off].to_int() != 0
    let len = @wire.message_len(all[:], at=off).unwrap()
    // A high-bit-set prefix decodes negative; reject that or a length past the cap
    // (surfacing RESOURCE_EXHAUSTED) instead of slicing the buffer out of bounds.
    if len < 0 || len > @wire.max_message_size {
      if c.grpc_status is None {
        c.grpc_status = Some(@wire.Status::code(ResourceExhausted))
      }
      break
    }
    if n - off < 5 + len {
      break
    }
    let body = all[off + 5:off + 5 + len].to_owned()
    // A reply message with the compression flag set is inflated under gzip. A decode
    // failure, or a compression encoding the client never advertised, fails the RPC
    // with INTERNAL rather than handing the caller the raw compressed bytes as if they
    // were the message (gRPC's answer for an undecodable reply).
    if compressed {
      // A reply the server says is compressed under an encoding we do not decode, or one
      // that will not inflate, fails the call rather than reaching the caller as bytes.
      match @wire.Encoding::of(c.resp_encoding[:]) {
        // A compressed flag under `identity` is a contradiction: the body cannot be both.
        Some(@wire.Encoding::Identity) => c.decode_failed = true
        Some(encoding) =>
          match encoding.decode(body[:]) {
            Some(m) => {
              c.messages.push(m)
              match stats {
                Some(h) => (h.rpc)(@wire.RpcStats::InPayload(length=m.length()))
                None => ()
              }
            }
            None => c.decode_failed = true
          }
        None => c.decode_failed = true
      }
    } else {
      c.messages.push(body)
      match stats {
        Some(h) => (h.rpc)(@wire.RpcStats::InPayload(length=body.length()))
        None => ()
      }
    }
    off = off + 5 + len
  }
  c.data_off = off
}

///|
/// Parse ASCII decimal `Bytes` (a `grpc-status` value) to an `Int`; non-digits stop
/// the scan.
fn ascii_bytes_to_int(b : Bytes) -> Int32 {
  let mut n = 0
  for i = 0; i < b.length(); i = i + 1 {
    let c = b[i].to_int()
    if c < 0x30 || c > 0x39 {
      break
    }
    n = n * 10 + (c - 0x30)
  }
  n
}

///|
/// Encode whole `millis` as a `grpc-timeout` header value (RFC gRPC HTTP/2 mapping):
/// the `m` (millisecond) unit when the count fits the 8-digit field, else seconds
/// with the `S` unit.
pub fn encode_grpc_timeout(millis : Int32) -> Bytes {
  if millis <= 99999999 {
    @utf8.encode(millis.to_string()) + b"m"
  } else {
    @utf8.encode((millis / 1000).to_string()) + b"S"
  }
}

///|
/// Percent-decode a received `grpc-message` value — the inverse of the server's `percent_encode`
/// (gRPC spec §"Responses"): each `%XX` escape becomes the byte its two hex digits name, every other
/// byte passes through, and a malformed escape is left literal; the result is read as UTF-8.
pub fn percent_decode(v : Bytes) -> String {
  @utf8.decode_lossy(@moonurl.unescape(v[:])[:])
}
