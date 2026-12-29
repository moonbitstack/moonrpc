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
