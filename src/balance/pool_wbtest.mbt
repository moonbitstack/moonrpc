// The gRPC client connection pool + picker (← subchannel pool / LB picker).

///|
test "pool: picks only READY sub-connections, round-robin over the ready set in resolver order" {
  let pool = ConnectionPool::new(["a:1", "b:2", "c:3"], policy=RoundRobin)
  // Nothing is ready yet.
  assert_eq(pool.pick(), None)
  assert_eq(pool.ready_addresses(), [])
  // Bring a and c up (b stays connecting).
  guard pool.subconn("a:1") is Some(a) else { fail("no a") }
  guard pool.subconn("b:2") is Some(b) else { fail("no b") }
  guard pool.subconn("c:3") is Some(c) else { fail("no c") }
  a.connect()
  a.on_connected()
  c.connect()
  c.on_connected()
  b.connect()
  // Only a and c are ready, in resolver order.
  assert_eq(pool.ready_addresses(), ["a:1", "c:3"])
  // Round-robin cycles over just the ready set.
  assert_eq(pool.pick(), Some("a:1"))
  assert_eq(pool.pick(), Some("c:3"))
  assert_eq(pool.pick(), Some("a:1"))
  // a fails → only c is ready.
  a.on_failure()
  assert_eq(pool.ready_addresses(), ["c:3"])
}

///|
test "pool: pick_first returns the first ready address in resolver order" {
  let pool = ConnectionPool::new(["a:1", "b:2", "c:3"])
  guard pool.subconn("b:2") is Some(b) else { fail("no b") }
  guard pool.subconn("c:3") is Some(c) else { fail("no c") }
  // a is not ready; b and c are.
  b.connect()
  b.on_connected()
  c.connect()
  c.on_connected()
  // pick_first takes the first READY one in order — b, not a.
  assert_eq(pool.pick(), Some("b:2"))
  assert_eq(pool.pick(), Some("b:2"))
}

///|
test "pool: moonpool slot lifecycle, reuse, limits, and idle eviction" {
  let limits = @moonpool.Limits::new(
    size=2,
    idle=1,
    keep=@moondate.Span::new(millis=500L),
    life=@moondate.Span::new(millis=5000L),
  )
  let pool = ConnectionPool::with_limits(["a:1"], limits)
  assert_true(pool.acquire_slot("missing:9", 0L) is None)
  assert_false(pool.register_slot("missing:9", 1, 0L))
  assert_false(pool.release_slot("missing:9", 1, 0L))
  assert_true(pool.pool_books("missing:9") is None)

  assert_true(pool.acquire_slot("a:1", 100L) is Some(@moonpool.Taken::Make))
  assert_true(pool.register_slot("a:1", 1, 100L))
  assert_true(pool.acquire_slot("a:1", 110L) is Some(@moonpool.Taken::Make))
  assert_true(pool.register_slot("a:1", 2, 110L))
  // At max capacity (size=2), third acquire waits.
  assert_true(pool.acquire_slot("a:1", 120L) is Some(@moonpool.Taken::Wait))

  // Returning slot 1 keeps it idle (idle cap = 1); returning slot 2 drops it.
  assert_true(pool.release_slot("a:1", 1, 200L))
  assert_false(pool.release_slot("a:1", 2, 210L))
  let books = pool.pool_books("a:1").unwrap()
  assert_eq(books.idle, 1)
  assert_eq(books.live, 1)

  // Re-acquiring before keep expires reuses slot 1.
  match pool.acquire_slot("a:1", 300L) {
    Some(@moonpool.Taken::Ready(id)) => assert_eq(id, 1)
    _ => fail("expected Ready(1)")
  }
  assert_true(pool.release_slot("a:1", 1, 350L))
  // Advancing past keep=500ms evicts slot 1.
  let evicted = pool.evict_idle(1000L)
  assert_eq(evicted.get("a:1"), Some([1]))
  let after = pool.pool_books("a:1").unwrap()
  assert_eq(after.idle, 0)
  assert_eq(after.retired, 1L)

  // Dynamically added address gets its own pool with the same limits.
  assert_true(pool.add("b:2"))
  assert_false(pool.add("b:2"))
  assert_true(pool.acquire_slot("b:2", 1000L) is Some(@moonpool.Taken::Make))
  assert_true(pool.register_slot("b:2", 7, 1000L))
  pool.drop_slot("b:2", 7)
  assert_eq(pool.pool_books("b:2").unwrap().live, 0)
}
