// Deadline budget propagation helpers shared across gRPC, Connect, and Web.

///|
/// A call deadline tracked against an injectable monotonic millisecond clock.
#derive(Eq, Debug)
pub(all) struct Deadline {
  at_ms : Int64
}

///|
pub fn Deadline::at(at_ms : Int64) -> Deadline {
  { at_ms, }
}

///|
/// Construct a deadline `timeout_ms` milliseconds from `now_ms`.
pub fn Deadline::after(now_ms : Int64, timeout_ms : Int64) -> Deadline {
  let clamped = if timeout_ms < 0L { 0L } else { timeout_ms }
  { at_ms: now_ms + clamped, }
}

///|
/// Remaining budget in milliseconds at `now_ms`, clamped to `[0, max]`.
pub fn Deadline::remaining_ms(self : Deadline, now_ms : Int64) -> Int64 {
  let rem = self.at_ms - now_ms
  if rem <= 0L {
    0L
  } else {
    rem
  }
}

///|
/// Whether the deadline has already expired at `now_ms`.
pub fn Deadline::expired(self : Deadline, now_ms : Int64) -> Bool {
  now_ms >= self.at_ms
}

///|
/// Propagate a deadline to an outgoing hop: when both parent and requested
/// child budgets are present, the tighter (smaller) deadline wins.
pub fn propagate_deadline(
  parent : Deadline?,
  child_timeout_ms : Int64?,
  now_ms : Int64,
) -> Deadline? {
  match (parent, child_timeout_ms) {
    (None, None) => None
    (Some(p), None) => Some(p)
    (None, Some(c)) => Some(Deadline::after(now_ms, c))
    (Some(p), Some(c)) => {
      let child = Deadline::after(now_ms, c)
      if child.at_ms < p.at_ms {
        Some(child)
      } else {
        Some(p)
      }
    }
  }
}

///|
/// Compute remaining budget for a downstream call given a total budget and
/// local elapsed milliseconds. Guaranteed non-negative and <= `total_ms`.
pub fn remaining_budget_ms(total_ms : Int64, elapsed_ms : Int64) -> Int64 {
  if total_ms <= 0L || elapsed_ms >= total_ms {
    0L
  } else if elapsed_ms <= 0L {
    total_ms
  } else {
    total_ms - elapsed_ms
  }
}

///|
/// Format a millisecond budget as a gRPC `grpc-timeout` header value.
pub fn format_timeout_ms(timeout_ms : Int64) -> String {
  let ms = if timeout_ms < 0L { 0L } else { timeout_ms }
  if ms == 0L {
    "0m"
  } else if ms >= 1000L && ms % 1000L == 0L && ms / 1000L <= 99999999L {
    (ms / 1000L).to_string() + "S"
  } else if ms <= 99999999L {
    ms.to_string() + "m"
  } else {
    let s = ms / 1000L
    if s <= 99999999L {
      s.to_string() + "S"
    } else {
      let m = s / 60L
      if m <= 99999999L {
        m.to_string() + "M"
      } else {
        "99999999H"
      }
    }
  }
}
