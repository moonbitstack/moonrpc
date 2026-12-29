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
