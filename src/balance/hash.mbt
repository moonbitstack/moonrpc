// Maglev-style consistent hash picker for session / tenant affinity.

///|
fn fnv1a_64(key : String) -> UInt64 {
  let mut h : UInt64 = 14695981039346656037UL
  for i = 0; i < key.length(); i = i + 1 {
    h = h ^ key[i].to_int().to_uint64()
    h = h * 1099511628211UL
  }
  h
}

///|
/// Consistent-hash picker using virtual ring / Maglev-style table lookup.
/// Keeps key-to-backend reassignment close to `1/N` when backends join or leave.
pub struct ConsistentHashPicker {
  table_size : Int32
  mut cached_nodes : Array[String]
  mut table : Array[Int32]
  mut fallback_cursor : Int32
}

///|
pub fn ConsistentHashPicker::new(
  table_size~ : Int32 = 257,
) -> ConsistentHashPicker {
  let m = if table_size < 17 { 17 } else { table_size }
  { table_size: m, cached_nodes: [], table: [], fallback_cursor: 0, }
}

///|
fn same_nodes(a : Array[String], b : ArrayView[String]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i = 0; i < a.length(); i = i + 1 {
    if a[i] != b[i] {
      return false
    }
  }
  true
}

///|
fn ConsistentHashPicker::rebuild(
  self : ConsistentHashPicker,
  nodes : ArrayView[String],
) -> Unit {
  let n = nodes.length()
  let m = self.table_size
  let next : Array[Int32] = Array::make(n, 0)
  let offsets : Array[Int32] = Array::make(n, 0)
  let skips : Array[Int32] = Array::make(n, 0)
  for i = 0; i < n; i = i + 1 {
    let h1 = fnv1a_64(nodes[i])
    let h2 = fnv1a_64("skip:" + nodes[i])
    offsets[i] = (h1 % m.to_uint64()).to_int()
    let raw_skip = (h2 % (m - 1).to_uint64()).to_int() + 1
    skips[i] = raw_skip
  }
  let entry : Array[Int32] = Array::make(m, -1)
  let mut filled = 0
  while filled < m {
    for i = 0; i < n; i = i + 1 {
      let mut c = (offsets[i] + next[i] * skips[i]) % m
      while entry[c] >= 0 {
        next[i] = next[i] + 1
        c = (offsets[i] + next[i] * skips[i]) % m
      }
      entry[c] = i
      next[i] = next[i] + 1
      filled = filled + 1
      if filled == m {
        break
      }
    }
  }
  self.cached_nodes = []
  for node in nodes {
    self.cached_nodes.push(node)
  }
  self.table = entry
}

///|
pub impl Picker for ConsistentHashPicker with fn pick(self, ready, ctx) {
  let n = ready.length()
  if n == 0 {
    return None
  }
  if n == 1 {
    return Some(ready[0])
  }
  let key = match ctx.hash_key {
    Some(k) if k.length() > 0 => k
    _ => {
      let idx = self.fallback_cursor % n
      self.fallback_cursor = (idx + 1) % n
      return Some(ready[idx])
    }
  }
  if !same_nodes(self.cached_nodes, ready) {
    self.rebuild(ready)
  }
  let slot = (fnv1a_64(key) % self.table_size.to_uint64()).to_int()
  let node_idx = self.table[slot]
  if node_idx >= 0 && node_idx < n {
    Some(ready[node_idx])
  } else {
    Some(ready[0])
  }
}

///|
pub impl Picker for ConsistentHashPicker with fn report(
  _self,
  _addr,
  _latency_ms,
  _ok,
  _now_ms,
) {
  ()
}
