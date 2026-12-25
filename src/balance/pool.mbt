// The gRPC client connection pool + picker (← gRPC's subchannel pool and LB picker): the Channel
// holds one `SubConn` per resolved address and, for each call, picks a READY one according to the
// load-balancing policy. This composes the connectivity state machine (which sub-connections are
// usable) with the LB policy (which usable one to use). It is the pure decision core — the Channel
// dials the sub-connections over real sockets and calls their transition methods as events happen.

///|
/// A pool of sub-connections, one per resolved address (in resolver order), that picks a READY one
/// per an `LbPolicy` and tracks per-address connection slot capacity and idle eviction through
/// `@moonpool.Pool`.
pub struct ConnectionPool {
  order : Array[String]
  subconns : Map[String, SubConn]
  pools : Map[String, @moonpool.Pool[Int32]]
  limits : @moonpool.Limits
  policy : LbPolicy
  mut cursor : Int32
}

///|
/// A pool over `addresses` (each a `host:port`), each sub-connection starting IDLE, choosing among
/// the READY ones with `policy` (default `PickFirst`) and using `@moonpool.limits` for per-address
/// slot capacity.
pub fn ConnectionPool::new(
  addresses : Array[String],
  policy~ : LbPolicy = PickFirst,
) -> ConnectionPool {
  ConnectionPool::with_limits(addresses, @moonpool.limits, policy~)
}

///|
/// A pool over `addresses` with explicit `@moonpool.Limits` for per-address slot capacity, idle
/// retention, and connection lifetime.
pub fn ConnectionPool::with_limits(
  addresses : Array[String],
  limits : @moonpool.Limits,
  policy~ : LbPolicy = PickFirst,
) -> ConnectionPool {
  let order : Array[String] = []
  let subconns : Map[String, SubConn] = Map([])
  let pools : Map[String, @moonpool.Pool[Int32]] = Map([])
  for address in addresses {
    order.push(address)
    subconns[address] = SubConn::new(address)
    pools[address] = @moonpool.Pool::new(limits~)
  }
  { order, subconns, pools, limits, policy, cursor: 0, }
}

///|
/// Add a sub-connection for `address` — a name that resolved to it after the pool was built
/// — and return whether it was new. Re-resolution feeds the pool this way, so a backend that
/// appeared since the channel started can be dialled without rebuilding the pool and losing
/// what the others' states are.
pub fn ConnectionPool::add(self : ConnectionPool, address : String) -> Bool {
  if self.subconns.get(address) is Some(_) {
    return false
  }
  self.order.push(address)
  self.subconns[address] = SubConn::new(address)
  self.pools[address] = @moonpool.Pool::new(limits=self.limits)
  true
}

///|
/// The sub-connection for `address`, if the pool has one — the handle the Channel drives.
pub fn ConnectionPool::subconn(
  self : ConnectionPool,
  address : String,
) -> SubConn? {
  self.subconns.get(address)
}

///|
fn ms_to_ns(now_ms : Int64) -> Int64 {
  now_ms * 1_000_000L
}

///|
/// Acquire a connection slot for `address` at `now_ms` via `@moonpool.Pool::take`.
/// Returns `None` if `address` is unknown to this pool.
pub fn ConnectionPool::acquire_slot(
  self : ConnectionPool,
  address : String,
  now_ms : Int64,
) -> @moonpool.Taken[Int32]? {
  match self.pools.get(address) {
    Some(p) => Some(p.take(ms_to_ns(now_ms)))
    None => None
  }
}

///|
/// Register a freshly opened connection slot `slot_id` for `address` after `acquire_slot`
/// returned `Some(Make)`. Returns `false` if `address` is unknown.
pub fn ConnectionPool::register_slot(
  self : ConnectionPool,
  address : String,
  slot_id : Int32,
  now_ms : Int64,
) -> Bool {
  match self.pools.get(address) {
    Some(p) => {
      p.made(slot_id, ms_to_ns(now_ms))
      true
    }
    None => false
  }
}

///|
/// Return a connection slot `slot_id` for `address` to its idle pool at `now_ms`.
/// Returns `true` when the slot was kept idle, `false` when retired or unknown.
pub fn ConnectionPool::release_slot(
  self : ConnectionPool,
  address : String,
  slot_id : Int32,
  now_ms : Int64,
) -> Bool {
  match self.pools.get(address) {
    Some(p) => p.give(slot_id, ms_to_ns(now_ms))
    None => false
  }
}

///|
/// Permanently drop a broken connection slot `slot_id` for `address`.
pub fn ConnectionPool::drop_slot(
  self : ConnectionPool,
  address : String,
  slot_id : Int32,
) -> Unit {
  if self.pools.get(address) is Some(p) {
    p.drop(slot_id)
  }
}

///|
/// Evict idle connection slots past their keep/life limits across every address at `now_ms`.
pub fn ConnectionPool::evict_idle(
  self : ConnectionPool,
  now_ms : Int64,
) -> Map[String, Array[Int32]] {
  let evicted : Map[String, Array[Int32]] = Map([])
  let now_ns = ms_to_ns(now_ms)
  for address in self.order {
    if self.pools.get(address) is Some(p) {
      let dropped = p.evict(now_ns)
      if dropped.length() > 0 {
        evicted[address] = dropped
      }
    }
  }
  evicted
}

///|
/// Current `@moonpool.Books` accounting snapshot for `address`, if present.
pub fn ConnectionPool::pool_books(
  self : ConnectionPool,
  address : String,
) -> @moonpool.Books? {
  match self.pools.get(address) {
    Some(p) => Some(p.books())
    None => None
  }
}

///|
/// The addresses of every READY sub-connection, in resolver order.
pub fn ConnectionPool::ready_addresses(self : ConnectionPool) -> Array[String] {
  let out : Array[String] = []
  for address in self.order {
    if self.subconns.get(address) is Some(sc) && sc.is_ready() {
      out.push(address)
    }
  }
  out
}

///|
/// Pick a READY sub-connection's address for the next call, applying the LB policy over just the
/// ready ones (← gRPC picker). `None` when no sub-connection is ready.
pub fn ConnectionPool::pick(self : ConnectionPool) -> String? {
  let ready = self.ready_addresses()
  let n = ready.length()
  guard n > 0 else { return None }
  match self.policy {
    PickFirst => Some(ready[0])
    RoundRobin => {
      let address = ready[self.cursor % n]
      self.cursor = (self.cursor + 1) % n
      Some(address)
    }
  }
}
