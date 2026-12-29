///|
/// Run one call from the interceptor chain inward: the chain first, then the call's
/// attempts under `retry`, transparently retrying a stream the server refused even
/// without one. The chain wraps the whole call, not each attempt, so a retry is one
/// invocation as far as an interceptor is concerned.
async fn Channel::call(
  self : Channel,
  invocation : @client.Invocation,
  once : async (@client.Invocation) -> @moonrpc.CallReply,
) -> @moonrpc.CallReply {
  let chain = @client.intercepted(self.interceptors, invocation => {
    // The service config fills in whatever the caller left unset for this method.
    let invocation = @client.resolve(invocation, self.config)
    let attempts = @moonrpc.Attempts::new(
      retry?=invocation.retry,
      throttle?=self.throttle,
    )
    attempting(
      attempts,
      self.roll,
      invocation.metadata,
      invocation.timeout_millis,
      (md, ms) => once({ ..invocation, metadata: md, timeout_millis: ms, }),
    )
  })
  chain(invocation)
}

///|
/// Make a unary call: one request message, one reply. `timeout_millis`, when set, is
/// sent as `grpc-timeout` and enforced locally across every attempt.
///
/// With a `retry` policy a failed call goes out again on a new stream as gRPC A6
/// says: while it is uncommitted, its status retryable, attempts left and the
/// channel not throttled, after the backoff or the server's pushback. Each retry
/// carries `grpc-previous-rpc-attempts`.
pub async fn Channel::unary(
  self : Channel,
  path : String,
  request : Bytes,
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  retry? : @moonrpc.Retry,
  wait_for_ready~ : Bool = false,
) -> @moonrpc.CallReply {
  self.call(
    {
      path,
      requests: [request],
      metadata,
      timeout_millis,
      retry,
      wait_for_ready,
    },
    inv => {
      let request = if inv.requests.length() > 0 {
        inv.requests[0]
      } else {
        b""
      }
      self.unary_once(inv.path, request, inv.metadata, inv.timeout_millis)
    },
  )
}

///|
/// Send `requests` on a new stream, half-close, and drive it to its reply.
async fn Channel::stream_once(
  self : Channel,
  path : String,
  requests : Array[Bytes],
  metadata : Array[@header.Header],
  timeout_millis : Int32?,
) -> @moonrpc.CallReply {
  let id = self.sending(() => {
    let id = self.engine.open(path, metadata~, timeout_millis?)
    for m in requests {
      write_frames(self.conn, self.engine.send(id, m))
    }
    write_frames(self.conn, self.engine.close_send(id))
    id
  })
  self.drive(id, timeout_millis)
}

///|
/// Make a server-streaming call: one request message, then read the ordered run of
/// reply messages (in `CallReply::messages`) until the server closes the stream.
/// `retry` works as for [`Channel::unary`]; a stream whose response headers arrived
/// is committed and never retried.
pub async fn Channel::server_streaming(
  self : Channel,
  path : String,
  request : Bytes,
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  retry? : @moonrpc.Retry,
  wait_for_ready~ : Bool = false,
) -> @moonrpc.CallReply {
  self.call(
    {
      path,
      requests: [request],
      metadata,
      timeout_millis,
      retry,
      wait_for_ready,
    },
    inv => {
      self.stream_once(inv.path, inv.requests, inv.metadata, inv.timeout_millis)
    },
  )
}

///|
/// Open a streaming call and collect at least `count` reply messages, returning as soon as that
/// many have arrived or the server ends the stream. This bounds an otherwise unbounded stream (a
/// subscription such as etcd's Watch, or a long server-streaming feed) to the messages the
/// caller wants. Pass `half_close=false` for a bidi subscription that keeps its request side
/// open.
pub async fn Channel::stream_take(
  self : Channel,
  path : String,
  request : Bytes,
  count : Int32,
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  half_close~ : Bool = true,
) -> Array[Bytes] {
  let id = self.sending(() => {
    let id = self.engine.open(path, metadata~, timeout_millis?)
    write_frames(self.conn, self.engine.send(id, request, end=half_close))
    id
  })
  let collected : Array[Bytes] = []
  // Taken before each step too: another call's read may already have fed this stream.
  for ;; {
    collected.append(self.engine.take_messages(id))
    if collected.length() >= count || self.engine.is_done(id) {
      return collected
    }
    self.advance()
  }
}

///|
/// Make a client-streaming call: send every message in `requests`, half-close, then
/// read the single reply. The whole request stream is in hand, so `retry` works as
/// for [`Channel::unary`].
pub async fn Channel::client_streaming(
  self : Channel,
  path : String,
  requests : Array[Bytes],
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  retry? : @moonrpc.Retry,
  wait_for_ready~ : Bool = false,
) -> @moonrpc.CallReply {
  self.call(
    { path, requests, metadata, timeout_millis, retry, wait_for_ready, },
    inv => {
      self.stream_once(inv.path, inv.requests, inv.metadata, inv.timeout_millis)
    },
  )
}

///|
/// Make a bidirectional-streaming call: send every message in `requests`, half-close,
/// then read the ordered run of reply messages the server produced (in
/// `CallReply::messages`). This is the eager form the engine's synchronous core
/// models — every request is sent before the replies are collected, which pairs with
/// the eager server `BidiHandler`. An interactive exchange, sending while receiving, is
/// what `MuxChannel` is for. Because every request is in hand, `retry` works as for
/// [`Channel::unary`].
pub async fn Channel::bidi(
  self : Channel,
  path : String,
  requests : Array[Bytes],
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  retry? : @moonrpc.Retry,
  wait_for_ready~ : Bool = false,
) -> @moonrpc.CallReply {
  self.call(
    { path, requests, metadata, timeout_millis, retry, wait_for_ready, },
    inv => {
      self.stream_once(inv.path, inv.requests, inv.metadata, inv.timeout_millis)
    },
  )
}
