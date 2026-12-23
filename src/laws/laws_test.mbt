///|
test "moonrpc formal laws" {
  assert_eq(@laws.clamp_grpc_code(-1), 2)
  assert_eq(@laws.clamp_grpc_code(99), 2)
  assert_eq(@laws.clamp_grpc_code(0), 0)
  assert_true(@laws.is_retryable_code(14))
  assert_false(@laws.is_retryable_code(0))
  assert_eq(@laws.remaining_deadline_ms(5000, 1200), 3800)
  assert_eq(@laws.remaining_deadline_ms(5000, 7000), 0)
  assert_eq(@laws.valid_code_preserved(0), 0)
  assert_eq(@laws.valid_code_preserved(16), 16)
}
