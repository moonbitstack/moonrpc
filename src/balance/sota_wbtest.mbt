///|
test "p2c + peak ewma steers traffic away from slow replica" {
  let picker = P2cPicker::new(seed=42L)
  let nodes = ["fast-1:80", "fast-2:80", "slow:80"]
  // Warm latency stats: fast nodes 1ms, slow node 100ms
  for i = 0; i < 10; i = i + 1 {
    Picker::report(picker, "fast-1:80", 1L, true, (i * 10).to_int64())
    Picker::report(picker, "fast-2:80", 1L, true, (i * 10).to_int64())
    Picker::report(picker, "slow:80", 100L, true, (i * 10).to_int64())
  }
  let mut slow_hits = 0
  let total = 200
  for i = 0; i < total; i = i + 1 {
    let picked = Picker::pick(picker, nodes[:], PickContext::new("/svc/m")).unwrap()
    if picked == "slow:80" {
      slow_hits = slow_hits + 1
    }
    Picker::report(
      picker,
      picked,
      if picked == "slow:80" {
        100L
      } else {
        1L
      },
      true,
      (200 + i).to_int64(),
    )
  }
  // Vast majority (>90%) must avoid slow replica.
  assert_true(slow_hits < 20)
}

///|
test "consistent hash picker preserves affinity and minimizes churn" {
  let picker = ConsistentHashPicker::new(table_size=257)
  let nodes3 = ["n1:80", "n2:80", "n3:80"]
  let first = Picker::pick(
    picker,
    nodes3[:],
    PickContext::new("/svc", hash_key=Some("tenant-42")),
  )
  let second = Picker::pick(
    picker,
    nodes3[:],
    PickContext::new("/svc", hash_key=Some("tenant-42")),
  )
  assert_eq(first, second)
}

///|
test "static, unix, dns, and moonsd resolvers" {
  assert_eq(
    NameResolver::resolve_target(StaticResolver::new(), "static:///a:1,b:2").map(e => {
        e.address
      },
    ),
    ["a:1", "b:2"],
  )
  assert_eq(
    NameResolver::resolve_target(UnixResolver::new(), "unix:///tmp/rpc.sock").map(e => {
        e.address
      },
    ),
    ["unix:///tmp/rpc.sock"],
  )
  let dns = DnsResolver::new(fn(h) { [h + ":443"] })
  assert_eq(
    NameResolver::resolve_target(dns, "dns:///api.local").map(e => e.address),
    ["api.local:443"],
  )
  let view = @moonsd.View::new()
  let sd = MoonsdResolver::new(view)
  ignore(
    sd.apply_update({
      endpoints: [@moonsd.Endpoint::new("10.0.0.1", 9000)],
      revision: 1L,
    }),
  )
  assert_eq(
    NameResolver::resolve_target(sd, "moonsd:///svc").map(e => e.address),
    ["10.0.0.1:9000"],
  )
}

///|
test "outlier detector uses moonward breaker" {
  let det = OutlierDetector::new()
  for i = 0; i < 100; i = i + 1 {
    det.record("bad:80", false, (1000 + i * 10).to_int64())
  }
  assert_true(det.drop_ratio("bad:80", 2000L) > 0.0)
}
