// Outlier detection wrapping `@moonward.Breaker` for unhealthy subchannels.

///|
/// Tracks per-address health via `@moonward.Breaker` so consistently failing
/// subchannels are automatically ejected until their recovery window elapses.
pub struct OutlierDetector {
  breakers : Map[String, @moonward.Breaker]
  sre : @moonward.Sre
}

///|
pub fn OutlierDetector::new(
  sre~ : @moonward.Sre = @moonward.sre,
) -> OutlierDetector {
  { breakers: {}, sre, }
}

///|
fn OutlierDetector::breaker(
  self : OutlierDetector,
  address : String,
  now_ms : Int64,
) -> @moonward.Breaker {
  match self.breakers.get(address) {
    Some(b) => b
    None => {
      let b = @moonward.Breaker::new(sre=self.sre, now=now_ms * 1_000_000L)
      self.breakers[address] = b
      b
    }
  }
}

///|
/// Whether `address` is currently allowed to receive traffic.
pub fn OutlierDetector::allow(
  self : OutlierDetector,
  address : String,
  now_ms : Int64,
  rand~ : Double = 0.5,
) -> Bool {
  let b = self.breaker(address, now_ms)
  b.allow(now_ms * 1_000_000L, rand) is Some(_)
}

///|
/// Record an RPC outcome for `address` in its `@moonward.Breaker`.
pub fn OutlierDetector::record(
  self : OutlierDetector,
  address : String,
  ok : Bool,
  now_ms : Int64,
) -> Unit {
  let b = self.breaker(address, now_ms)
  match b.allow(now_ms * 1_000_000L, 0.99) {
    Some(p) =>
      if ok {
        p.pass(now_ms * 1_000_000L)
      } else {
        p.fail(now_ms * 1_000_000L)
      }
    None => ()
  }
}

///|
/// Current drop ratio `[0.0, 1.0]` for `address`.
pub fn OutlierDetector::drop_ratio(
  self : OutlierDetector,
  address : String,
  now_ms : Int64,
) -> Double {
  self.breaker(address, now_ms).ratio(now_ms * 1_000_000L)
}
