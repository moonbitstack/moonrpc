///|
test "zstd compressor round-trip and bomb guard" {
  let payload = b"hello world hello world hello world hello world hello world"
  let reg = CompressorRegistry::defaults()
  let compressed = reg.compress("zstd", payload[:]).unwrap()
  let decoded = reg.decompress("zstd", compressed[:], limit=1024).unwrap()
  assert_eq(decoded, payload)
  // Bomb guard: output larger than limit is rejected immediately.
  assert_eq(reg.decompress("zstd", compressed[:], limit=10), None)
  // Encoding enum also supports Zstd.
  assert_eq(Encoding::of(b"zstd"), Some(Encoding::Zstd))
  assert_eq(Encoding::Zstd.code(), "zstd")
  assert_eq(
    negotiated(Encoding::Zstd, @utf8.encode(accept_encodings)[:]),
    Encoding::Zstd,
  )
}

///|
test "deadline propagation keeps tighter budget" {
  let parent = Deadline::after(1000L, 150L)
  assert_eq(parent.remaining_ms(1100L), 50L)
  assert_eq(parent.expired(1150L), true)
  // Child requests 200ms after 100ms elapsed -> parent's 50ms remaining wins.
  let prop1 = propagate_deadline(Some(parent), Some(200L), 1100L).unwrap()
  assert_eq(prop1.at_ms, 1150L)
  // Child requests 20ms after 100ms elapsed -> tighter 20ms wins.
  let prop2 = propagate_deadline(Some(parent), Some(20L), 1100L).unwrap()
  assert_eq(prop2.at_ms, 1120L)
  assert_eq(remaining_budget_ms(150L, 100L), 50L)
  assert_eq(remaining_budget_ms(150L, 200L), 0L)
  assert_eq(format_timeout_ms(50L), "50m")
  assert_eq(format_timeout_ms(3000L), "3S")
}

///|
test "w3c traceparent parse, inject, extract, and reject zero ids" {
  let tp = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  let ctx = TraceContext::parse(tp, tracestate=Some("rojo=00f067aa")).unwrap()
  assert_eq(ctx.sampled(), true)
  assert_eq(ctx.to_traceparent(), tp)
  let headers : Array[@header.Header] = []
  inject_trace_context(headers, ctx)
  let out = extract_trace_context(headers).unwrap()
  assert_eq(out, ctx)
  // All-zero trace-id must be rejected.
  assert_eq(
    TraceContext::parse(
      "00-00000000000000000000000000000000-00f067aa0ba902b7-01",
    ),
    None,
  )
}
