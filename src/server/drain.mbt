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
