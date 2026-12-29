///|
/// Hand the far end back the window one consumed message cost. Without this a long stream
/// stops after the first window's worth: the peer has no other way to learn that the message
/// left this end's buffer.
async fn Exchange::credit(
  self : Exchange,
  octets : Int32,
) -> Unit raise @wire.StatusError {
  let meta = StreamFeedbackMeta::new(
    window_increment=octets.reinterpret_as_uint(),
  )
  self.write(Frame::new(Feedback, self.id, meta.encode()))
}

///|
/// The next message the far end sent, or `None` once it has closed the stream.
pub async fn Exchange::next(self : Exchange) -> Bytes? raise @wire.StatusError {
  if self.queue.length() > 0 {
    return Some(self.queue.remove(0))
  }
  if self.ended {
    return None
  }
  for ;; {
    let frame = self.client.receive()
    if frame.stream_id != self.id {
      continue
    }
    match frame.kind {
      Data => {
        self.credit(frame.payload.length())
        return Some(frame.payload)
      }
      Close => {
        self.finish_with(frame)
        return None
      }
      _ => ()
    }
  }
}

///|
/// Close the send side and read what the far end still owes: the messages this call never
/// asked for land in [`Exchange::replies`] once the stream is over.
///
/// Nothing is written after the CLOSE. A FEEDBACK for a message that arrives behind it is a
/// frame for a stream the far end has already forgotten — tRPC-Go answers one with
/// `uninitialized meta` and drops the connection — and the window it would have returned is
/// worth nothing to a stream that is ending.
pub async fn Exchange::close(self : Exchange) -> Unit raise @wire.StatusError {
  if self.ended {
    return
  }
  self.write(Frame::new(Close, self.id, StreamCloseMeta::new().encode()))
  for ;; {
    let frame = self.client.receive()
    if frame.stream_id != self.id {
      continue
    }
    match frame.kind {
      Data => self.queue.push(frame.payload)
      Close => {
        self.finish_with(frame)
        break
      }
      _ => ()
    }
  }
}

///|
/// The messages that arrived while the send side was still open, in the order they came.
pub fn Exchange::replies(self : Exchange) -> Array[Bytes] {
  self.queue
}

///|
/// The trailing metadata the far end closed with.
pub fn Exchange::trailers(self : Exchange) -> Array[@header.Header] {
  self.trailers
}

///|
/// Whether the far end has closed.
pub fn Exchange::ended(self : Exchange) -> Bool {
  self.ended
}

///|
async fn Exchange::write(
  self : Exchange,
  frame : Frame,
) -> Unit raise @wire.StatusError {
  self.client.link.write(frame.encode()) catch {
    error => raise @wire.StatusError(Unavailable, error.to_string())
  }
}

///|
/// Take the outcome a CLOSE frame carries: OK closes the stream, anything else is raised, and
/// the metadata the far end attached is kept.
fn Exchange::finish_with(
  self : Exchange,
  frame : Frame,
) -> Unit raise @wire.StatusError {
  self.ended = true
  let meta = StreamCloseMeta::decode(frame.payload) catch {
    _ => StreamCloseMeta::new()
  }
  for name, value in meta.trans_info {
    self.trailers.push({ name: @utf8.encode(name), value, })
  }
  if meta.ret != 0 || meta.func_ret != 0 {
    raise @wire.StatusError(
      if meta.ret != 0 {
        ret_status(meta.ret)
      } else {
        @wire.Status::of(meta.func_ret)
      },
      @utf8.decode_lossy(meta.message),
    )
  }
}

///|
/// One frame from the far end, as the call's own failure if the link is gone.
async fn Client::receive(self : Client) -> Frame raise @wire.StatusError {
  self.link.read() catch {
    error => raise @wire.StatusError(Unavailable, error.to_string())
  }
}

///|
/// A client-streaming call: every request out, then the one reply. The send side closes before
/// anything is read, which is what tells the far end that the requests are all there.
pub async fn Client::client_stream(
  self : Client,
  path : String,
  requests : Array[Bytes],
  metadata~ : Array[@header.Header] = [],
  content_encoding~ : UInt32 = compress_none,
) -> Bytes raise @wire.StatusError {
  let exchange = self.open(path, metadata~, content_encoding~)
  for request in requests {
    exchange.send(request)
  }
  exchange.close()
  match exchange.replies() {
    [one, ..] => one
    [] =>
      raise @wire.StatusError(
        Internal,
        "a client-streaming call answered no message",
      )
  }
}

///|
/// A bidirectional call driven to its end: every request out, then every reply, in the order
/// they arrived. A caller that wants the answers while it is still sending uses
/// [`Client::open`] instead.
pub async fn Client::bidi(
  self : Client,
  path : String,
  requests : Array[Bytes],
  metadata~ : Array[@header.Header] = [],
  content_encoding~ : UInt32 = compress_none,
) -> Array[Bytes] raise @wire.StatusError {
  let exchange = self.open(path, metadata~, content_encoding~)
  for request in requests {
    exchange.send(request)
  }
  exchange.close()
  exchange.replies()
}

///|
/// A streaming call: INIT, one DATA per request, CLOSE, then every reply until the far end
/// closes. It is [`Client::bidi`] under a name that says what the four cardinalities of gRPC
/// call it, and the messages come back in the order they arrived.
pub async fn Client::stream(
  self : Client,
  path : String,
  requests : Array[Bytes],
  metadata~ : Array[@header.Header] = [],
  content_encoding~ : UInt32 = compress_none,
) -> Array[Bytes] raise @wire.StatusError {
  self.bidi(path, requests, metadata~, content_encoding~)
}

///|
/// One call through the generated stubs. A path the client was told is streaming takes
/// the four-frame route; anything else is a unary call, and more than one request on a
/// unary path is what gRPC calls a cardinality violation.
pub impl @client.Caller for Client with fn invoke(
  self,
  path,
  requests,
  metadata,
  timeout_millis,
  retry,
) {
  if retry is Some(_) {
    raise @wire.StatusError(
      Unimplemented,
      "a tRPC client does not retry; a call is one frame on one connection",
    )
  }
  let messages = if self.streams.contains(path) {
    self.stream(path, requests, metadata~)
  } else {
    match requests {
      [request] => [self.unary(path, request, metadata~, timeout_millis?)]
      _ =>
        raise @wire.StatusError(
          InvalidArgument,
          "a unary tRPC call carries exactly one request message",
        )
    }
  }
  {
    status: b"",
    grpc_status: 0,
    grpc_message: "",
    headers: [],
    messages,
    trailers: [],
    committed: true,
    unprocessed: false,
  }
}

///|
pub extend Client with @client.Caller::{invoke}
