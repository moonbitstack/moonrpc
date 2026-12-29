// The tRPC client half: one call is one frame out and one frame back, or a stream of
// frames either way. Written against a link that moves bytes, so the socket is `net/`'s
// business and a test needs none.

///|
/// Where a client's frames go. A link owns one connection and hands one frame at a time,
/// which is what a multiplexed stream needs and what a test double stands in for.
pub(open) trait Link {
  async fn write(Self, Bytes) -> Unit raise TrpcError
  async fn read(Self) -> Frame raise TrpcError
}

///|
/// A client over one link. `caller` is the name the far end sees; `next_id` numbers calls
/// the way the reference implementations do, from one, so a trace of this client reads
/// like a trace of theirs.
pub struct Client {
  link : &Link
  caller : String
  streams : Set[String]
  mut next_id : Int64
}

///|
pub fn Client::new(link : &Link, caller~ : String = "moonrpc.client") -> Client {
  { link, caller, streams: Set([]), next_id: 0, }
}

///|
/// Treat the methods of `file` as streaming, so a generated stub's call reaches a
/// streaming method with the frames a streaming method expects. A path nothing declared
/// is a unary call.
pub fn Client::declare_streams(
  self : Client,
  file : @mpreflect.FileDescriptor,
) -> Unit {
  for service in file.services {
    for definition in service.methods {
      if definition.streaming_client || definition.streaming_server {
        self.streams.insert("/" + service.full_name + "/" + definition.name)
      }
    }
  }
}

///|
fn Client::id(self : Client) -> Int64 {
  self.next_id = self.next_id + 1
  self.next_id
}

///|
/// The service part of a path: `/package.Service/Method` names `package.Service`.
fn callee_of(path : String) -> String {
  match path.split("/").collect() {
    ["", service, ..] => service.to_owned()
    _ => path
  }
}

///|
/// Whether a reply's code means the call failed, and what to raise when it does. A
/// failure a handler chose travels in `func_ret`; one the framework reports, in `ret`.
fn refuse(response : Response) -> Unit raise @wire.StatusError {
  if response.ret != 0 {
    raise @wire.StatusError(
      ret_status(response.ret),
      @utf8.decode_lossy(response.error_msg),
    )
  }
  if response.func_ret != 0 {
    raise @wire.StatusError(
      @wire.Status::of(response.func_ret),
      @utf8.decode_lossy(response.error_msg),
    )
  }
}

///|
/// One unary call: the request frame out, the reply frame back.
pub async fn Client::unary(
  self : Client,
  path : String,
  body : Bytes,
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  content_encoding~ : UInt32 = compress_none,
) -> Bytes raise @wire.StatusError {
  let id = self.id()
  let request = Request::new(
    caller=self.caller,
    callee=callee_of(path),
    func=path,
    request_id=id.to_int().reinterpret_as_uint(),
    timeout=match timeout_millis {
      Some(millis) => if millis > 0 { millis.reinterpret_as_uint() } else { 0 }
      None => 0
    },
    content_encoding~,
    trans_info=headers_trans_info(metadata),
  )
  let header = request.encode()
  let payload = @buffer.Buffer()
  payload.write_bytesview(header)
  payload.write_bytesview(encode_body(content_encoding, body))
  let frame = Frame::new(
    Unary,
    id,
    payload.to_bytes(),
    header_len=header.length(),
  )
  self.link.write(frame.encode()) catch {
    error => raise @wire.StatusError(Unavailable, error.to_string())
  }
  let reply = self.link.read() catch {
    error => raise @wire.StatusError(Unavailable, error.to_string())
  }
  guard reply.kind == Unary else {
    raise @wire.StatusError(
      Internal,
      "a unary call was answered with a streaming frame",
    )
  }
  let response = Response::decode(reply.header()) catch {
    _ => raise @wire.StatusError(Internal, "the reply header did not decode")
  }
  refuse(response)
  match decode_body(response.content_encoding, reply.body()) {
    Some(body) => body
    None =>
      raise @wire.StatusError(Internal, "the reply body did not decompress")
  }
}

///|
/// A streaming call in progress, which the caller drives message by message. This is the shape
/// a bidirectional call needs: send one, read the answers to it, send the next. A call that
/// sends everything before reading anything is the same object used without `next` in between.
struct Exchange {
  client : Client
  id : Int64
  // Whether the far end has closed, so a caller may keep asking and get `None`.
  mut ended : Bool
  // The replies that arrived while nothing was reading them — a call that closes its send side
  // before reading gets all of them here.
  queue : Array[Bytes]
  trailers : Array[@header.Header]
  // Octets the far end still permits this call to send, as INIT and FEEDBACK frames count it.
  // Negative means the far end named no window, and this end does not throttle: a peer that
  // never said how much it can take is not one to stall on a number it never gave.
  mut send_window : Int64
}

///|
/// Open a stream: INIT out, and the far end's INIT read before the first message, so a refusal
/// is a refusal of the call rather than of a message in it.
pub async fn Client::open(
  self : Client,
  path : String,
  metadata~ : Array[@header.Header] = [],
  content_encoding~ : UInt32 = compress_none,
) -> Exchange raise @wire.StatusError {
  let id = self.id()
  let init = StreamInitMeta::new(
    request_meta=StreamInitRequestMeta::new(
      caller=self.caller,
      callee=callee_of(path),
      func=path,
      trans_info=headers_trans_info(metadata),
    ),
    content_encoding~,
  )
  let exchange : Exchange = {
    client: self,
    id,
    ended: false,
    queue: [],
    trailers: [],
    send_window: -1L,
  }
  exchange.write(Frame::new(Init, id, init.encode()))
  for ;; {
    let frame = self.receive()
    if frame.stream_id != id {
      continue
    }
    match frame.kind {
      Init => {
        let meta = StreamInitMeta::decode(frame.payload) catch {
          _ =>
            raise @wire.StatusError(Internal, "the INIT frame did not decode")
        }
        if meta.response_meta.ret != 0 {
          raise @wire.StatusError(
            ret_status(meta.response_meta.ret),
            @utf8.decode_lossy(meta.response_meta.error_msg),
          )
        }
        // The window the far end opened with. Zero is "no window named", not "no room".
        exchange.send_window = if meta.window == 0 {
          -1L
        } else {
          meta.window.to_int64()
        }
        break
      }
      Close => {
        exchange.finish_with(frame)
        break
      }
      _ => ()
    }
  }
  exchange
}

///|
/// One message out.
pub async fn Exchange::send(
  self : Exchange,
  body : Bytes,
) -> Unit raise @wire.StatusError {
  guard !self.ended else {
    raise @wire.StatusError(Internal, "a message after the stream closed")
  }
  if self.send_window >= 0 && body.length().to_int64() > self.send_window {
    self.await_window(body.length().to_int64())
  }
  self.write(Frame::new(Data, self.id, body))
  if self.send_window >= 0 {
    self.send_window = self.send_window - body.length().to_int64()
  }
}

///|
/// Wait until the far end's window can take `needed` octets. Frames that arrive while waiting
/// are not lost: a reply goes to the queue, a CLOSE ends the call, and a FEEDBACK adds its
/// credit. A message larger than the window as it stands waits for the credit that covers it,
/// which is what the window is for — writing past it is what a strict peer closes a connection
/// over, and tRPC-Go does.
async fn Exchange::await_window(
  self : Exchange,
  needed : Int64,
) -> Unit raise @wire.StatusError {
  while self.send_window >= 0 && self.send_window < needed && !self.ended {
    let frame = self.client.receive()
    if frame.stream_id != self.id {
      continue
    }
    match frame.kind {
      Feedback => {
        let meta = StreamFeedbackMeta::decode(frame.payload) catch {
          _ => StreamFeedbackMeta::new()
        }
        self.send_window = self.send_window + meta.window_increment.to_int64()
      }
      Data => {
        self.credit(frame.payload.length())
        self.queue.push(frame.payload)
      }
      Close => self.finish_with(frame)
      _ => ()
    }
  }
}
