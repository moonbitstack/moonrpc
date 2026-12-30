// The load-balanced gRPC client: a `ManagedChannel` dials one real `Channel` per resolved
// address, tracks each address's connectivity in the pure `@moonrpc.ConnectionPool`, and
// routes every call to a READY sub-connection its LB policy picks. This is where the pure
// decision cores (connectivity state machine + pool + picker) meet real sockets — the pool
// says *which* address to use, this drives the actual bytes over that address's connection.

///|
/// A load-balanced channel over several backends. The pool holds one sub-connection per
/// address (its connectivity state); `channels` holds the live `Channel` for each address
/// that dialed successfully.
pub struct ManagedChannel {
  pool : @moonrpc.ConnectionPool
  targets : Array[(String, Int32)]
  channels : Map[String, Channel]
  throttle : @moonrpc.Throttle?
  roll : () -> Double
  // The TLS configuration every sub-connection dials with; `None` for h2c.
  tls : @tls.Client?
  // The client interceptor chain every call goes through, outermost first.
  interceptors : Array[@client.Interceptor]
  // What every sub-connection compresses its requests with, if anything.
  encoding : @moonrpc.Encoding?
  // The reconnect clock: how long after a failed dial the next one may be made.
  reconnect : @moonrpc.Reconnect
  // Where the address list came from, when it came from a name: re-dialling asks it again,
  // so a backend that moved or a replica that appeared is picked up.
  resolve : (() -> Array[(String, Int32)])?
  // Where every sub-connection reports its calls, applied to each as it dials.
  mut stats : @wire.StatsHandler?
  // The service config whose per-method settings every call falls back on.
  config : @moonrpc.ServiceConfig?
}

///|
/// Add a client interceptor to this channel: every call it makes from now on runs through
/// it, whichever of the four call kinds it is.
pub fn ManagedChannel::add_interceptor(
  self : ManagedChannel,
  interceptor : @client.Interceptor,
) -> Unit {
  self.interceptors.push(interceptor)
}

///|
/// Report every call on every sub-connection to `handler`, now and after any redial.
pub fn ManagedChannel::set_stats_handler(
  self : ManagedChannel,
  handler : @wire.StatsHandler,
) -> Unit {
  self.stats = Some(handler)
  for _addr, ch in self.channels {
    ch.set_stats_handler(handler)
  }
}

///|
/// The `grpc-status` an RPC gets when no backend is reachable.
fn unavailable_reply() -> @moonrpc.CallReply {
  {
    status: b"",
    grpc_status: @moonrpc.Status::code(Unavailable),
    grpc_message: "no backend available",
    headers: [],
    messages: [],
    trailers: [],
    committed: false,
    unprocessed: false,
  }
}

///|
/// Dial every backend in `targets` (each a `host, port`), marking each sub-connection READY
/// on a successful connect and TRANSIENT_FAILURE on a dial error, then load-balance calls
/// across the ones that came up. Addresses keep their given order, which is the order
/// `RoundRobin` cycles and `PickFirst` prefers.
///
/// `throttling` and `rand` are as for [`Channel::connect`]: the backends are one
/// server name, so they share one throttle.
pub async fn ManagedChannel::connect(
  targets : Array[(String, Int32)],
  policy~ : @moonrpc.LbPolicy = PickFirst,
  throttling? : @moonrpc.Throttling,
  rand? : () -> Double,
  tls? : @tls.Client,
  interceptors? : Array[@client.Interceptor],
  encoding? : @moonrpc.Encoding,
  backoff? : @moonward.Backoff,
  resolve? : () -> Array[(String, Int32)],
  config? : @moonrpc.ServiceConfig,
  name? : String,
) -> ManagedChannel {
  let keys = targets.map(t => t.0 + ":" + t.1.to_string())
  let pool = @moonrpc.ConnectionPool::new(keys, policy~)
  let channels : Map[String, Channel] = Map([])
  for t in targets {
    let key = t.0 + ":" + t.1.to_string()
    guard pool.subconn(key) is Some(sc) else { continue }
    sc.connect()
    try {
      let ch = Channel::connect(t.0, t.1, tls?, encoding?, name?)
      channels[key] = ch
      sc.on_connected()
    } catch {
      _ => sc.on_failure()
    }
  }
  let chan = {
    pool,
    targets,
    channels,
    throttle: throttling.map(@moonrpc.Throttle::new),
    roll: rand.unwrap_or(system_roll()),
    tls,
    interceptors: interceptors.unwrap_or([]),
    encoding,
    reconnect: @moonrpc.Reconnect::new(
      backoff=backoff.unwrap_or(@moonrpc.backoff),
    ),
    resolve,
    stats: None,
    config,
  }
  if channels.length() == 0 {
    // Nothing came up at dial time: the first call waits out one backoff rather than
    // hammering the same dead addresses.
    chan.reconnect.failed(@async.now(), roll=(chan.roll)())
  }
  chan
}

///|
/// Resolve `name`'s A records via the DNS server at `dns_server:dns_port`, then dial each
/// resolved address at `target_port` and load-balance across them — gRPC's `dns:///`
/// target end to end (name resolution feeding the connection pool).
pub async fn ManagedChannel::dns_connect(
  dns_server : String,
  dns_port : Int32,
  name : String,
  target_port : Int32,
  policy~ : @moonrpc.LbPolicy = PickFirst,
  id~ : Int32 = 0x2a2a,
  throttling? : @moonrpc.Throttling,
  rand? : () -> Double,
  tls? : @tls.Client,
  interceptors? : Array[@client.Interceptor],
  encoding? : @moonrpc.Encoding,
) -> ManagedChannel {
  let addrs = resolve_a(dns_server, dns_port, name, id~)
  ManagedChannel::connect(
    addrs.map(a => (a, target_port)),
    policy~,
    throttling?,
    rand?,
    tls?,
    interceptors?,
    encoding?,
  )
}

///|
/// The live `Channel` for the next attempt, chosen by the pool's picker over the
/// READY sub-connections. A connection that has received GOAWAY opens no stream, so
/// the next live one stands in for it. `None` when nothing is reachable.
fn ManagedChannel::pick(self : ManagedChannel) -> (String, Channel)? {
  if self.pool.pick() is Some(address) &&
    self.channels.get(address) is Some(ch) &&
    !ch.engine.goaway_received() {
    return Some((address, ch))
  }
  for address in self.pool.ready_addresses() {
    if self.channels.get(address) is Some(ch) && !ch.engine.goaway_received() {
      return Some((address, ch))
    }
  }
  None
}

///|
/// A READY backend that no in-flight attempt has claimed, preferring one this call
/// has not tried yet, together with its address. Hedging races backends, and a second
/// attempt on the backend already working on the call would only add load.
fn ManagedChannel::pick_unused(
  self : ManagedChannel,
  claimed : Array[String],
  tried~ : Array[String] = [],
) -> (String, Channel)? {
  let mut fallback = None
  for address in self.pool.ready_addresses() {
    guard !claimed.contains(address) &&
      self.channels.get(address) is Some(ch) &&
      !ch.engine.goaway_received() else {
      continue
    }
    if !tried.contains(address) {
      return Some((address, ch))
    }
    if fallback is None {
      fallback = Some((address, ch))
    }
  }
  fallback
}

///|
/// The addresses of every backend currently carrying calls, in resolver order — the READY
/// subset the picker draws from.
pub fn ManagedChannel::ready_addresses(self : ManagedChannel) -> Array[String] {
  self.pool.ready_addresses()
}

///|
/// Take `address` out of rotation: its connection failed, so the next call goes elsewhere,
/// and the next dial to anything waits out the backoff — a backend that just dropped is not
/// asked again in the same millisecond.
fn ManagedChannel::lost(self : ManagedChannel, address : String) -> Unit {
  if self.channels.get(address) is Some(ch) {
    ch.close()
  }
  self.channels.remove(address)
  if self.pool.subconn(address) is Some(sc) {
    sc.on_failure()
  }
  self.reconnect.failed(@async.now(), roll=(self.roll)())
}

///|
/// Dial every backend that has no connection, for when no backend is left to pick.
async fn ManagedChannel::redial(self : ManagedChannel) -> Unit {
  for target in self.targets {
    let address = target.0 + ":" + target.1.to_string()
    if self.channels.contains(address) {
      continue
    }
    guard self.pool.subconn(address) is Some(sc) else { continue }
    sc.connect()
    try {
      let ch = Channel::connect(target.0, target.1, tls?=self.tls)
      match self.stats {
        Some(handler) => ch.set_stats_handler(handler)
        None => ()
      }
      self.channels[address] = ch
      sc.on_connected()
    } catch {
      _ => sc.on_failure()
    }
  }
}

///|
/// Run a call's attempts, each on a backend picked for it, so a retry can land on a
/// different backend from the attempt that failed (gRPC A6). A connection that fails under
/// an attempt takes its backend out of rotation and makes the attempt `UNAVAILABLE`, whether
/// or not the server ran the call, so only a policy written for that retries it. With no
/// READY backend the channel dials again; if none answers, the attempt is `UNAVAILABLE` too.
async fn ManagedChannel::call(
  self : ManagedChannel,
  invocation : @client.Invocation,
  send : async (Channel, @client.Invocation) -> @moonrpc.CallReply,
) -> @moonrpc.CallReply {
  let chain = @client.intercepted(self.interceptors, invocation => {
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
      (md, ms) => {
        // Picking advances a round robin, so it happens once per attempt that has a
        // backend.
        let picked = match self.pick() {
          Some(_) as found => found
          None =>
            if invocation.wait_for_ready {
              // WaitForReady: hold the call until a backend comes up, redialing, rather
              // than failing fast with UNAVAILABLE. A deadline, when the call has one,
              // still ends the wait from the outside.
              let mut found : (String, Channel)? = None
              while found is None {
                self.redial()
                match self.pick() {
                  Some(_) as f => found = f
                  None => @async.sleep(20)
                }
              }
              found
            } else {
              self.redial()
              self.pick()
            }
        }
        match picked {
          Some((address, ch)) =>
            send(ch, { ..invocation, metadata: md, timeout_millis: ms, }) catch {
              _ => {
                self.lost(address)
                unavailable_reply()
              }
            }
          None => unavailable_reply()
        }
      },
    )
  })
  chain(invocation)
}
