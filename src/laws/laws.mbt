///|
pub fn clamp_grpc_code(
  code : Int32,
) -> Int32 where {
  proof_ensure: r => valid_grpc_code(r),
} {
  if code < 0 {
    2
  } else if code > 16 {
    2
  } else {
    code
  }
}

///|
#proof_pure
pub fn is_retryable_code(code : Int32) -> Bool {
  code == 4 || code == 8 || code == 14
}

///|
pub fn remaining_deadline_ms(
  total_ms : Int32,
  elapsed_ms : Int32,
) -> Int32 where {
  proof_require: total_ms >= 0 && elapsed_ms >= 0,
  proof_ensure: r => r >= 0 && r <= total_ms,
} {
  if elapsed_ms >= total_ms {
    0
  } else {
    total_ms - elapsed_ms
  }
}

///|
pub fn valid_code_preserved(
  code : Int32,
) -> Int32 where {
  proof_require: code >= 0 && code <= 16,
  proof_ensure: r => r == code,
} {
  if code < 0 {
    2
  } else if code > 16 {
    2
  } else {
    code
  }
}

///|
/// HTTP/2 flow control window addition stays clamped in `[0, 2^31 - 1]`.
pub fn window_add_bounded(
  current : Int32,
  delta : Int32,
) -> Int32 where {
  proof_require: current >= 0 && current <= 2147483647 && delta >= 0,
  proof_ensure: r => r >= current && r <= 2147483647,
} {
  if delta > 2147483647 - current {
    2147483647
  } else {
    current + delta
  }
}

///|
/// HTTP/2 flow control window consumption never underflows below zero.
pub fn window_sub_nonneg(
  current : Int32,
  amount : Int32,
) -> Int32 where {
  proof_require: current >= 0 && amount >= 0,
  proof_ensure: r => r >= 0 && r <= current,
} {
  if amount >= current {
    0
  } else {
    current - amount
  }
}

///|
/// Client-initiated stream IDs advance strictly monotonically along odd integers.
pub fn next_client_stream_id(
  last_id : Int32,
) -> Int32 where {
  proof_require: last_id >= 1 && last_id % 2 == 1 && last_id <= 2147483645,
  proof_ensure: r => r > last_id && r % 2 == 1 && r <= 2147483647,
} {
  last_id + 2
}

///|
/// Server-initiated stream IDs advance strictly monotonically along even integers.
pub fn next_server_stream_id(
  last_id : Int32,
) -> Int32 where {
  proof_require: last_id >= 2 && last_id % 2 == 0 && last_id <= 2147483644,
  proof_ensure: r => r > last_id && r % 2 == 0 && r <= 2147483646,
} {
  last_id + 2
}

///|
/// gRPC A6 retry throttle token deposit preserves `[0, max_tokens]`.
pub fn retry_token_deposit(
  tokens : Int32,
  max_tokens : Int32,
  gain : Int32,
) -> Int32 where {
  proof_require: tokens >= 0 &&
  max_tokens >= 0 &&
  tokens <= max_tokens &&
  gain >= 0,
  proof_ensure: r => r >= tokens && r <= max_tokens,
} {
  if gain > max_tokens - tokens {
    max_tokens
  } else {
    tokens + gain
  }
}

///|
/// gRPC A6 retry throttle token withdrawal never goes negative.
pub fn retry_token_withdraw(
  tokens : Int32,
  cost : Int32,
) -> Int32 where {
  proof_require: tokens >= 0 && cost >= 0,
  proof_ensure: r => r >= 0 && r <= tokens,
} {
  if cost >= tokens {
    0
  } else {
    tokens - cost
  }
}

///|
/// Total mapping from gRPC status code to ErrorClass tag:
/// `0` = Ok, `1` = Refused, `2` = Exceeded, `3` = Broken.
pub fn status_to_error_class(
  code : Int32,
) -> Int32 where {
  proof_ensure: r => r >= 0 && r <= 3,
} {
  if code == 0 {
    0
  } else if code == 8 {
    2
  } else if code == 4 || code == 14 {
    3
  } else {
    1
  }
}

///|
/// Cascading deadline budget: nested hop never exceeds parent remaining budget.
pub fn cascading_deadline_monotone(
  parent_rem_ms : Int32,
  local_elapsed_ms : Int32,
  child_cap_ms : Int32,
) -> Int32 where {
  proof_require: parent_rem_ms >= 0 &&
  local_elapsed_ms >= 0 &&
  child_cap_ms >= 0,
  proof_ensure: r => r >= 0 && r <= parent_rem_ms && r <= child_cap_ms,
} {
  let rem = if local_elapsed_ms >= parent_rem_ms {
    0
  } else {
    parent_rem_ms - local_elapsed_ms
  }
  if child_cap_ms < rem {
    child_cap_ms
  } else {
    rem
  }
}
