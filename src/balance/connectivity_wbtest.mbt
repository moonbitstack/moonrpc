// The gRPC sub-connection connectivity state machine (← gRPC `connectivity.State`).

///|
test "connectivity: a subconn walks IDLE→CONNECTING→READY, fails, retries, and shuts down" {
  let sc = SubConn::new("host:1")
  assert_eq(sc.state, Idle)
  assert_eq(sc.is_ready(), false)
  // Connect and come up ready.
  sc.connect()
  assert_eq(sc.state, Connecting)
  sc.on_connected()
  assert_eq(sc.state, Ready)
  assert_eq(sc.is_ready(), true)
  // A ready connection going idle returns to IDLE.
  sc.on_idle()
  assert_eq(sc.state, Idle)
  // Connect again, but this time it fails → transient failure.
  sc.connect()
  sc.on_failure()
  assert_eq(sc.state, TransientFailure)
  assert_eq(sc.is_ready(), false)
  // Transient failure retries via CONNECTING.
  sc.connect()
  assert_eq(sc.state, Connecting)
  // Shutdown is terminal: further connects are no-ops.
  sc.shutdown()
  assert_eq(sc.state, Shutdown)
  sc.connect()
  assert_eq(sc.state, Shutdown)
  sc.on_failure()
  assert_eq(sc.state, Shutdown)
}

///|
test "backoff: the gRPC preset grows by the factor, caps, and spreads ±20%" {
  assert_eq(backoff.base.nanos, 1_000_000_000L)
  assert_eq(backoff.cap.nanos, 120_000_000_000L)
  assert_eq(backoff.factor, 1.6)
  assert_eq(backoff.jitter, @moonward.Spread(0.2))
  assert_eq(min_connect_timeout.nanos, 20_000_000_000L)
  assert_eq(backoff.delay(1, random=0.5).nanos / 1_000_000L, 1000L)
  assert_eq(backoff.delay(2, random=0.5).nanos / 1_000_000L, 1600L)
  assert_eq(backoff.delay(3, random=0.5).nanos / 1_000_000L, 2560L)
  assert_eq(backoff.delay(20, random=0.5).nanos / 1_000_000L, 120_000L)
  assert_eq(backoff.delay(60, random=0.5).nanos / 1_000_000L, 120_000L)
  let low = backoff.delay(1, random=0.0).nanos / 1_000_000L
  let high = backoff.delay(1, random=0.99).nanos / 1_000_000L
  assert_eq(low, 800L)
  assert_true(high <= 1200L)
  assert_true(high > 1190L)
}

///|
test "backoff: a dial that worked starts the schedule over" {
  let clock = Reconnect::new(now=1000L)
  assert_eq(clock.due(1000L), true)
  clock.failed(1000L, roll=0.5)
  assert_eq(clock.due(1500L), false)
  assert_eq(clock.wait_millis(1500L), 500L)
  assert_eq(clock.due(2000L), true)
  clock.failed(2000L, roll=0.5)
  assert_eq(clock.wait_millis(2000L), 1600L)
  clock.succeeded()
  assert_eq(clock.failures, 0)
  assert_eq(clock.due(2000L), true)
}
