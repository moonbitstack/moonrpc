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
          s.ctx.cancel.cancel(reason=Some("RST_STREAM"))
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
    cancel: @stream.CancelToken::new(),
  }
  match self.stats {
    Some(h) => {
      (h.rpc)(@wire.RpcStats::Begin(path=s.path, name=method_name(s.path)))
      (h.rpc)(@wire.RpcStats::InHeader(metadata~))
    }
    None => ()
  }
}
