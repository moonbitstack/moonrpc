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
