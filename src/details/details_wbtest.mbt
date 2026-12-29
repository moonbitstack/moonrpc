///|
test "rich details json round-trip and fail_with_details" {
  let d1 = RichDetail::BadRequest({
    field_violations: [{ field: "email", description: "invalid format", }],
  })
  let decoded = RichDetail::from_json(d1.type_url(), d1.to_json()).unwrap()
  assert_eq(decoded, d1)
  let d2 = RichDetail::RetryInfo({ seconds: 5L, nanos: 0, })
  assert_eq(RichDetail::from_json(d2.type_name(), d2.to_json()), Some(d2))
  let ctx = @stream.RpcContext::empty()
  fail_with_details(ctx, @wire.Status::InvalidArgument, "bad input", [d1, d2])
  assert_eq(ctx.status_fail, Some((3, "bad input")))
  assert_eq(ctx.error_details.length(), 2)
}
