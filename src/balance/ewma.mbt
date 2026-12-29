// Power-of-Two-Choices (P2C) + Peak EWMA latency-aware load balancer.

///|
/// Tracks exponentially weighted moving average latency with peak decay and
/// inflight concurrency weight for a single backend endpoint.
pub struct PeakEwma {
  decay_ms : Double
  mut ewma_ms : Double
  mut inflight : Int32
  mut last_ts_ms : Int64
  mut failures : Int32
}

///|
pub fn PeakEwma::new(
  decay_ms~ : Double = 10_000.0,
  initial_ms~ : Double = 1.0,
) -> PeakEwma {
  {
    decay_ms: if decay_ms <= 0.0 {
      10_000.0
    } else {
      decay_ms
    },
    ewma_ms: if initial_ms <= 0.0 {
      1.0
    } else {
      initial_ms
    },
    inflight: 0,
    last_ts_ms: 0L,
    failures: 0,
  }
}

///|
/// Record a completed call latency in milliseconds.
pub fn PeakEwma::observe(
  self : PeakEwma,
  rtt_ms : Int64,
  ok : Bool,
  now_ms : Int64,
) -> Unit {
  let rtt = if rtt_ms < 0L { 0.0 } else { rtt_ms.to_double() }
  let dt = if self.last_ts_ms == 0L || now_ms <= self.last_ts_ms {
    0.0
  } else {
    (now_ms - self.last_ts_ms).to_double()
  }
  self.last_ts_ms = now_ms
  let alpha = if dt <= 0.0 {
    0.5
  } else {
    let ratio = dt / self.decay_ms
    if ratio >= 1.0 {
      0.9
    } else {
      1.0 / (1.0 + 1.0 / ratio)
    }
  }
  let sample = if rtt > self.ewma_ms { rtt } else { rtt }
  self.ewma_ms = if sample > self.ewma_ms {
    sample
  } else {
    (1.0 - alpha) * self.ewma_ms + alpha * sample
  }
  if ok {
    self.failures = 0
  } else {
    self.failures = self.failures + 1
  }
  if self.inflight > 0 {
    self.inflight = self.inflight - 1
  }
}

///|
/// Mark a call entering this endpoint.
pub fn PeakEwma::begin(self : PeakEwma) -> Unit {
  self.inflight = self.inflight + 1
}

///|
/// Lower score is healthier / faster.
pub fn PeakEwma::score(self : PeakEwma) -> Double {
  let penalty = 1.0 + self.failures.to_double() * 5.0
  let base = if self.ewma_ms < 0.1 { 0.1 } else { self.ewma_ms }
  base * (self.inflight + 1).to_double() * penalty
}

///|
/// P2C + Peak EWMA picker: samples two candidate endpoints deterministically
/// and routes to the lower-load one, steering away from slow or failing replicas.
pub struct P2cPicker {
  stats : Map[String, PeakEwma]
  decay_ms : Double
  mut seed : Int64
}

///|
pub fn P2cPicker::new(
  decay_ms~ : Double = 10_000.0,
  seed~ : Int64 = 0x5eed_cafeL,
) -> P2cPicker {
  { stats: {}, decay_ms, seed, }
}

///|
fn P2cPicker::entry(self : P2cPicker, addr : String) -> PeakEwma {
  match self.stats.get(addr) {
    Some(e) => e
    None => {
      let e = PeakEwma::new(decay_ms=self.decay_ms)
      self.stats[addr] = e
      e
    }
  }
}

///|
fn P2cPicker::next_index(self : P2cPicker, bound : Int32) -> Int32 {
  // LCG (numerical recipes) — deterministic, pure, Sans-I/O across all targets.
  self.seed = self.seed * 6364136223846793005L + 1442695040888963407L
  let raw = (self.seed >> 16) & 0x7fff_ffffL
  (raw % bound.to_int64()).to_int()
}

///|
pub impl Picker for P2cPicker with fn pick(self, ready, _ctx) {
  let n = ready.length()
  if n == 0 {
    return None
  }
  if n == 1 {
    self.entry(ready[0]).begin()
    return Some(ready[0])
  }
  let i = self.next_index(n)
  let mut j = self.next_index(n - 1)
  if j >= i {
    j = j + 1
  }
  let a = ready[i]
  let b = ready[j]
  let sa = self.entry(a).score()
  let sb = self.entry(b).score()
  let chosen = if sa <= sb { a } else { b }
  self.entry(chosen).begin()
  Some(chosen)
}

///|
pub impl Picker for P2cPicker with fn report(self, addr, latency_ms, ok, now_ms) {
  self.entry(addr).observe(latency_ms, ok, now_ms)
}
