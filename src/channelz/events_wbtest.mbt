///|
test "channelz error ring evicts oldest and tracks total" {
  let ring = ErrorRing::new(capacity=3)
  ring.record(1L, 14, "e1")
  ring.record(2L, 14, "e2")
  ring.record(3L, 4, "e3")
  ring.record(4L, 8, "e4")
  assert_eq(ring.len(), 3)
  assert_eq(ring.total_count(), 4L)
  assert_eq(ring.snapshot().map(e => e.message), ["e2", "e3", "e4"])
  let tls = TlsSummary::new(
    cipher_suite="TLS_AES_256_GCM_SHA384",
    peer_subject="svc.local",
  )
  assert_eq(tls.alpn, "h2")
  assert_eq(tls.verified, true)
}
