// Cooperative cascading cancellation tree for RPC streams and outgoing calls.

///|
/// A cooperative cancellation token that propagates cancellation to all child
/// tokens derived via `child()`.
pub struct CancelToken {
  mut cancelled : Bool
  mut reason : String?
  children : Array[CancelToken]
  hooks : Array[(String?) -> Unit]
}

///|
/// Create a fresh, uncancelled root token.
pub fn CancelToken::new() -> CancelToken {
  { cancelled: false, reason: None, children: [], hooks: [], }
}

///|
/// Whether this token (or an ancestor) has been cancelled.
pub fn CancelToken::is_cancelled(self : CancelToken) -> Bool {
  self.cancelled
}

///|
/// Optional human-readable cancellation reason.
pub fn CancelToken::reason(self : CancelToken) -> String? {
  self.reason
}

///|
/// Derive a child token whose cancellation cascades from `self`.
/// If `self` is already cancelled, the child is returned pre-cancelled.
pub fn CancelToken::child(self : CancelToken) -> CancelToken {
  let c : CancelToken = {
    cancelled: self.cancelled,
    reason: self.reason,
    children: [],
    hooks: [],
  }
  if !self.cancelled {
    self.children.push(c)
  }
  c
}

///|
/// Register a callback invoked once when this token transitions to cancelled.
/// If already cancelled, invokes `cb` immediately.
pub fn CancelToken::on_cancel(
  self : CancelToken,
  cb : (String?) -> Unit,
) -> Unit {
  if self.cancelled {
    cb(self.reason)
  } else {
    self.hooks.push(cb)
  }
}

///|
/// Cancel this token and cascade recursively to every child token.
pub fn CancelToken::cancel(
  self : CancelToken,
  reason~ : String? = None,
) -> Unit {
  if self.cancelled {
    return
  }
  self.cancelled = true
  self.reason = reason
  let hooks = self.hooks.copy()
  self.hooks.clear()
  for cb in hooks {
    cb(reason)
  }
  let kids = self.children.copy()
  self.children.clear()
  for child in kids {
    child.cancel(reason~)
  }
}
