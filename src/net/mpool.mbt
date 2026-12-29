///|
/// Make a unary call on a picked backend, under `retry` as [`Channel::unary`] does it.
pub async fn ManagedChannel::unary(
  self : ManagedChannel,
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
    (ch, invocation) => {
      let request = if invocation.requests.length() > 0 {
        invocation.requests[0]
      } else {
        b""
      }
      ch.unary_once(
        invocation.path,
        request,
        invocation.metadata,
        invocation.timeout_millis,
      )
    },
  )
}

///|
/// Make a unary call under `hedging` (gRPC A6): the first attempt at once, another
/// every `delay` on a backend no other attempt holds, until one settles the call.
///
/// A non-fatal status sends the next attempt at once. The server's pushback either
/// stops further attempts or sets when the next one goes. Past the first, an attempt
/// goes out only while the channel's throttle allows it. When the last attempt ends
/// without settling the call and no other can start, its reply is the answer.
pub async fn ManagedChannel::unary_hedged(
  self : ManagedChannel,
  path : String,
  request : Bytes,
  hedging~ : @moonrpc.Hedging = @moonrpc.hedging,
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
) -> @moonrpc.CallReply {
  let left = budget(timeout_millis)
  let run = () => {
    @async.with_task_group(g => {
      let finished : @aqueue.Queue[(String, @moonrpc.CallReply)] = @aqueue.Queue::Queue(
        kind=Unbounded,
      )
      let claimed : Array[String] = []
      let tried : Array[String] = []
      let mut started = 0
      let mut running = 0
      let mut stopped = false
      let can_start = () => {
        !stopped &&
        hedging.more(started) &&
        (started == 0 || self.throttle.map(t => t.allows()).unwrap_or(true))
      }
      let start = () => {
        guard can_start() &&
          self.pick_unused(claimed, tried~) is Some((address, ch)) else {
          return false
        }
        claimed.push(address)
        tried.push(address)
        let md = with_previous(metadata, started)
        let ms = left()
        started += 1
        running += 1
        g.spawn_bg(() => {
          finished.put((address, ch.unary_once(path, request, md, ms)))
        })
        true
      }
      // The timer only matters while there is an attempt to start and a backend
      // free to start it on; otherwise only a reply can change anything.
      let waiting = () => {
        can_start() && self.pick_unused(claimed, tried~) is Some(_)
      }
      let delay = (hedging.delay.nanos / 1_000_000L).to_int()
      let mut wait = delay
      let mut last = unavailable_reply()
      guard start() else { return last }
      for ;; {
        let next = if waiting() {
          @async.with_timeout_opt(wait, () => finished.get())
        } else {
          Some(finished.get())
        }
        match next {
          None => {
            ignore(start())
            wait = delay
          }
          Some((address, reply)) => {
            running -= 1
            last = reply
            claimed.retain(a => a != address)
            if hedging.commits(reply.grpc_status) {
              if reply.grpc_status == 0 && self.throttle is Some(t) {
                t.pass()
              }
              g.return_immediately(reply)
            }
            if self.throttle is Some(t) {
              t.fail()
            }
            match @moonrpc.Pushback::read(reply.trailers) {
              Stop => stopped = true
              After(span) => wait = (span.nanos / 1_000_000L).to_int()
              Absent => {
                ignore(start())
                wait = delay
              }
            }
            if running == 0 && !start() {
              return last
            }
          }
        }
      }
      last
    })
  }
  match timeout_millis {
    None => run()
    Some(ms) =>
      match (@async.with_timeout_opt(ms, run) : @moonrpc.CallReply?) {
        Some(reply) => reply
        None => deadline_reply()
      }
  }
}

///|
/// Make a server-streaming call on a picked backend, under `retry`.
pub async fn ManagedChannel::server_streaming(
  self : ManagedChannel,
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
    (ch, invocation) => {
      ch.stream_once(
        invocation.path,
        invocation.requests,
        invocation.metadata,
        invocation.timeout_millis,
      )
    },
  )
}

///|
/// Make a client-streaming call on a picked backend, under `retry`.
pub async fn ManagedChannel::client_streaming(
  self : ManagedChannel,
  path : String,
  requests : Array[Bytes],
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  retry? : @moonrpc.Retry,
  wait_for_ready~ : Bool = false,
) -> @moonrpc.CallReply {
  self.call(
    { path, requests, metadata, timeout_millis, retry, wait_for_ready, },
    (ch, invocation) => {
      ch.stream_once(
        invocation.path,
        invocation.requests,
        invocation.metadata,
        invocation.timeout_millis,
      )
    },
  )
}

///|
/// Make a bidirectional-streaming call on a picked backend, under `retry`.
pub async fn ManagedChannel::bidi(
  self : ManagedChannel,
  path : String,
  requests : Array[Bytes],
  metadata~ : Array[@header.Header] = [],
  timeout_millis? : Int32,
  retry? : @moonrpc.Retry,
  wait_for_ready~ : Bool = false,
) -> @moonrpc.CallReply {
  self.call(
    { path, requests, metadata, timeout_millis, retry, wait_for_ready, },
    (ch, invocation) => {
      ch.stream_once(
        invocation.path,
        invocation.requests,
        invocation.metadata,
        invocation.timeout_millis,
      )
    },
  )
}

///|
/// Close every live backend connection.
pub fn ManagedChannel::close(self : ManagedChannel) -> Unit {
  for _addr, ch in self.channels {
    ch.close()
  }
}
