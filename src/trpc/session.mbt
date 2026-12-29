///|
fn unary_failure(request_id : UInt32, ret : Int32, message : String) -> Bytes {
  let response = Response::new(request_id~, ret~)
  response.error_msg = @utf8.encode(message)
  let header = response.encode()
  Frame::new(Unary, request_id.to_int64(), header, header_len=header.length()).encode()
}

///|
fn Session::open(self : Session, frame : Frame) -> Array[Bytes] {
  let meta = StreamInitMeta::decode(frame.payload) catch {
    _ =>
      return [
        stream_init_failure(
          frame.stream_id,
          ret_server_decode,
          "the INIT frame did not decode",
        ),
      ]
  }
  let path = meta.request_meta.path()
  let request = Request::new(
    caller=@utf8.decode_lossy(meta.request_meta.caller),
    callee=@utf8.decode_lossy(meta.request_meta.callee),
    func=path,
    request_id=frame.stream_id.to_int().reinterpret_as_uint(),
    content_type=meta.content_type,
    content_encoding=meta.content_encoding,
    trans_info=meta.request_meta.trans_info,
  )
  let ctx : @stream.RpcContext = {
    path,
    metadata: trans_info_headers(meta.request_meta.trans_info),
    deadline_millis: None,
    resp_headers: [],
    resp_trailers: [],
    status_fail: None,
    error_details: [],
    di_scope: None,
    cancel: @stream.CancelToken::new(),
  }
  match self.server.handler(path) {
    None =>
      return [
        stream_init_failure(
          frame.stream_id,
          ret_server_nofunc,
          "no method is registered at " + path,
        ),
      ]
    Some(handler) =>
      match handler {
        @stream.Handler::Unary(_) =>
          return [
            stream_init_failure(
              frame.stream_id,
              ret_server_nofunc,
              path + " is a unary method; a streaming call cannot reach it",
            ),
          ]
        _ => ()
      }
  }
  let bidi = match self.server.handler(path) {
    Some(@stream.Handler::Bidi(f)) => Some(f(ctx))
    _ => None
  }
  let live : Live = { path, ctx, request, inbound: [], bidi, }
  self.streams[frame.stream_id] = live
  self.windows[frame.stream_id] = if meta.window == 0 {
    -1L
  } else {
    meta.window.to_int64()
  }
  self.pending[frame.stream_id] = []
  let reply = StreamInitMeta::new(
    request_meta=meta.request_meta,
    response_meta=StreamInitResponseMeta::new(),
    window=init_window_size,
    content_type=meta.content_type,
    content_encoding=meta.content_encoding,
  )
  [
    Frame::new(Init, frame.stream_id, reply.encode()).encode(),
    feedback(frame.stream_id, meta.window),
  ]
}

///|
fn stream_init_failure(
  stream_id : Int64,
  ret : Int32,
  message : String,
) -> Bytes {
  let meta = StreamInitMeta::new(
    response_meta=StreamInitResponseMeta::new(ret~, error_msg=message),
  )
  Frame::new(Init, stream_id, meta.encode()).encode()
}

///|
fn feedback(stream_id : Int64, increment : UInt32) -> Bytes {
  Frame::new(
    Feedback,
    stream_id,
    StreamFeedbackMeta::new(window_increment=increment).encode(),
  ).encode()
}

///|
fn Session::receive(self : Session, frame : Frame) -> Array[Bytes] {
  match self.streams.get(frame.stream_id) {
    None => []
    Some(live) =>
      match live.bidi {
        Some(bidi) => {
          let replies = (bidi.on_message)(frame.payload)
          let out = []
          for reply in replies {
            out.push(Frame::new(Data, frame.stream_id, reply).encode())
          }
          // Grant back what this frame cost, which is what keeps a sender that honours
          // the window going on a long stream.
          out.push(
            feedback(
              frame.stream_id,
              frame.payload.length().reinterpret_as_uint(),
            ),
          )
          out
        }
        None => {
          live.inbound.push(frame.payload)
          [
            feedback(
              frame.stream_id,
              frame.payload.length().reinterpret_as_uint(),
            ),
          ]
        }
      }
  }
}

///|
fn Session::close(self : Session, frame : Frame) -> Array[Bytes] {
  let live = match self.streams.get(frame.stream_id) {
    None => return []
    Some(live) => live
  }
  let meta = StreamCloseMeta::decode(frame.payload) catch {
    _ => StreamCloseMeta::new()
  }
  if meta.close_type == close_reset {
    let reset = StreamCloseMeta::new(close_type=close_reset)
    return [Frame::new(Close, frame.stream_id, reset.encode()).encode()]
  }
  let (replies, ret, message) = match live.bidi {
    Some(bidi) => {
      let replies = (bidi.on_end)()
      (replies, 0, "")
    }
    None =>
      match self.server.handler(live.path) {
        None =>
          ([], ret_server_nofunc, "no method is registered at " + live.path)
        Some(handler) =>
          match handler {
            @stream.Handler::ServerStreaming(f) =>
              match live.inbound {
                [one, ..] => (f(live.ctx, one), 0, "")
                [] =>
                  (
                    [],
                    ret_server_decode,
                    "the stream carried no request message",
                  )
              }
            @stream.Handler::ClientStreaming(f) =>
              ([f(live.ctx, live.inbound)], 0, "")
            _ =>
              (
                [],
                ret_server_nofunc,
                live.path + " has no handler for a streaming call",
              )
          }
      }
  }
  let (ret, message) = match live.ctx.status_fail {
    Some((code, why)) => (status_ret(@wire.Status::of(code)), why)
    None => (ret, message)
  }
  let out = []
  for reply in replies {
    out.push(
      Frame::new(
        Data,
        frame.stream_id,
        encode_body(live.request.content_encoding, reply),
      ).encode(),
    )
  }
  let closing = StreamCloseMeta::new(ret~, message~)
  for header in live.ctx.resp_trailers {
    closing.trans_info[@utf8.decode_lossy(header.name)] = header.value
  }
  out.push(Frame::new(Close, frame.stream_id, closing.encode()).encode())
  out
}

///|
/// The streams this session still holds open, for a driver that has to report them.
pub fn Session::open_streams(self : Session) -> Int32 {
  let mut n = 0
  for _, _ in self.streams {
    n = n + 1
  }
  n
}
