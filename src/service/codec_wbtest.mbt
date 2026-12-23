///|
priv struct XorCodec {
  mask : Byte
}

///|
impl Codec for XorCodec with fn name(_self) {
  "xor"
}

///|
impl Codec for XorCodec with fn content_subtype(_self) {
  "xor"
}

///|
impl Codec for XorCodec with fn encode(self, msg) {
  let payload = @mpproto.encode(msg)
  Bytes::makei(payload.length(), i => payload[i] ^ self.mask)
}

///|
impl Codec for XorCodec with fn decode(self, payload, msg) {
  let raw = Bytes::makei(payload.length(), i => payload[i] ^ self.mask)
  @mpproto.decode(raw[:], msg)
}

///|
test "CodecRegistry provides built-in proto/json and custom Codec roundtrip" {
  let reg = CodecRegistry::new()
  assert_true(reg.lookup("proto") is Some(_))
  assert_true(reg.lookup("application/grpc+json") is Some(_))
  assert_true(reg.lookup("application/connect+proto") is Some(_))

  let xor : XorCodec = { mask: b'\x5a', }
  reg.register(xor)
  let found = match reg.lookup("application/grpc+xor") {
    Some(c) => c
    None => fail("expected xor codec")
  }
  let req = @gen.HealthCheckRequest::new()
  req.set_service("demo.Svc")
  let enc = found.encode(req)
  let dec = @gen.HealthCheckRequest::new()
  found.decode(enc[:], dec)
  assert_eq(dec.service(), "demo.Svc")
}
