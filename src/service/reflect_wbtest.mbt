///|
fn echo_desc() -> (@mpreflect.MessageDescriptor, @mpreflect.FieldDescriptor) {
  let field : @mpreflect.FieldDescriptor = {
    name: "text",
    full_name: "test.Echo.text",
    number: 1,
    kind: @mpreflect.Kind::String,
    cardinality: @mpreflect.Cardinality::Optional,
    json_name: "text",
    text_name: "text",
    has_presence: false,
    is_extension: false,
    is_map: false,
    packed: false,
    oneof_index: None,
    message_type: None,
    enum_type: None,
    has_default: false,
    default_value: @mpreflect.Value::String(""),
    default_enum_name: None,
    containing_message: "test.Echo",
    map_key_field: None,
    map_value_field: None,
  }
  let desc : @mpreflect.MessageDescriptor = {
    name: "Echo",
    full_name: "test.Echo",
    syntax: @mpreflect.Syntax::Proto3,
    fields: [field],
    oneofs: [],
    is_map_entry: false,
    reserved_names: [],
    reserved_ranges: [],
    required_numbers: [],
    extension_ranges: [],
    nested_messages: [],
    nested_enums: [],
    nested_extensions: [],
    file_path: "echo.proto",
    map_key: None,
    map_value: None,
  }
  (desc, field)
}

///|
test "unary round trips moonproto dynamic message" {
  let (desc, field) = echo_desc()
  let template = @mpdyn.Message::new(desc)
  let req = template.fresh()
  req.set(field, @mpreflect.Value::String("hello"))
  let raw = @mpproto.encode(req)
  let h = unary(template, (_ctx, m) => {
    let out = template.fresh()
    out.set(field, m.get(field))
    out
  })
  guard h is Unary(f) else { fail("expected Unary handler") }
  let ctx = @stream.RpcContext::empty()
  let reply_bytes = f(ctx, raw)
  assert_eq(ctx.status_fail, None)
  let decoded = template.fresh()
  @mpproto.decode(reply_bytes[:], decoded)
  assert_true(decoded.get(field) is @mpreflect.Value::String("hello"))
}

///|
test "unary reports INTERNAL on invalid protobuf wire bytes" {
  let (desc, _) = echo_desc()
  let template = @mpdyn.Message::new(desc)
  let h = unary(template, (_ctx, m) => m)
  guard h is Unary(f) else { fail("expected Unary handler") }
  let ctx = @stream.RpcContext::empty()
  let _ = f(ctx, b"\x0a\x10hi")
  assert_true(
    ctx.status_fail is Some((code, _)) && code == @wire.Status::Internal.code(),
  )
}

///|
test "server_streaming, client_streaming, bidi, and bidi_each over moonproto" {
  let (desc, field) = echo_desc()
  let template = @mpdyn.Message::new(desc)
  let req = template.fresh()
  req.set(field, @mpreflect.Value::String("x"))
  let raw = @mpproto.encode(req)
  let sh = server_streaming(template, (_ctx, m) => [m, m])
  guard sh is ServerStreaming(sf) else { fail("expected ServerStreaming") }
  let sctx = @stream.RpcContext::empty()
  assert_eq(sf(sctx, raw).length(), 2)
  assert_eq(sctx.status_fail, None)
  let ch = client_streaming(template, (_ctx, ms) => ms[0])
  guard ch is ClientStreaming(cf) else { fail("expected ClientStreaming") }
  let cctx = @stream.RpcContext::empty()
  let cout = cf(cctx, [raw, raw])
  assert_eq(cctx.status_fail, None)
  let cd = template.fresh()
  @mpproto.decode(cout[:], cd)
  assert_true(cd.get(field) is @mpreflect.Value::String("x"))
  let bh = bidi(template, (_ctx, ms) => ms)
  guard bh is Bidi(bf) else { fail("expected Bidi") }
  let bctx = @stream.RpcContext::empty()
  let session = bf(bctx)
  assert_eq((session.on_message)(raw).length(), 0)
  assert_eq((session.on_end)().length(), 1)
  assert_eq(bctx.status_fail, None)
  let eh = bidi_each(template, (_ctx, m) => [m], end=_ctx => [template.fresh()])
  guard eh is Bidi(ef) else { fail("expected Bidi") }
  let ectx = @stream.RpcContext::empty()
  let es = ef(ectx)
  assert_eq((es.on_message)(raw).length(), 1)
  assert_eq((es.on_end)().length(), 1)
  assert_eq(ectx.status_fail, None)
}
