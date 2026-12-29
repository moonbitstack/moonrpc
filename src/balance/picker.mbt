// Open load-balancing `Picker` trait and built-in PickFirst / RoundRobin pickers.

///|
/// Context passed to a `Picker` on each outbound RPC.
#derive(Eq, Debug)
pub(all) struct PickContext {
  path : String
  hash_key : String?
  now_ms : Int64
}

///|
pub fn PickContext::new(
  path : String,
  hash_key~ : String? = None,
  now_ms~ : Int64 = 0L,
) -> PickContext {
  { path, hash_key, now_ms, }
}

///|
/// Open picker contract for choosing one READY endpoint address.
/// Custom strategies (weighted, zone-aware, canary, etc.) implement this trait.
pub(open) trait Picker {
  fn pick(Self, ArrayView[String], PickContext) -> String?
  fn report(Self, String, latency_ms : Int64, ok : Bool, now_ms : Int64) -> Unit
}

///|
/// Always picks the first READY address.
pub struct PickFirstPicker {
  unit : Unit
}

///|
pub fn PickFirstPicker::new() -> PickFirstPicker {
  { unit: (), }
}

///|
pub impl Picker for PickFirstPicker with fn pick(_self, ready, _ctx) {
  if ready.length() == 0 {
    None
  } else {
    Some(ready[0])
  }
}

///|
pub impl Picker for PickFirstPicker with fn report(
  _self,
  _addr,
  _latency_ms,
  _ok,
  _now_ms,
) {
  ()
}

///|
/// Cycles evenly through all READY addresses.
pub struct RoundRobinPicker {
  mut cursor : Int32
}

///|
pub fn RoundRobinPicker::new() -> RoundRobinPicker {
  { cursor: 0, }
}

///|
pub impl Picker for RoundRobinPicker with fn pick(self, ready, _ctx) {
  let n = ready.length()
  if n == 0 {
    return None
  }
  let idx = if self.cursor < 0 { 0 } else { self.cursor % n }
  self.cursor = (idx + 1) % n
  Some(ready[idx])
}

///|
pub impl Picker for RoundRobinPicker with fn report(
  _self,
  _addr,
  _latency_ms,
  _ok,
  _now_ms,
) {
  ()
}
