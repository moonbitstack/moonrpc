// Tests for the ServerReflection service against its descriptor database.

///|
fn greet_reflection() -> ReflectionService {
  let refl = ReflectionService::new()
  refl.add_file(greet_file())
  refl
}

///|
test "ServerReflectionRequest: oneof arms round-trip" {
  let cases : Array[ReflectionRequest] = [
    ListServices("*"),
    FileByFilename("greet.proto"),
    FileContainingSymbol("greet.Greeter"),
  ]
  for req in cases {
    let back = decode_reflection_request(encode_reflection_request(req))
    assert_eq(back == req, true)
  }
}

///|
test "ListServices returns every registered service" {
  let refl = greet_reflection()
  let resp = refl.handle(encode_reflection_request(ListServices("*")))
  match decode_reflection_response(resp) {
    ServiceList(names) => {
      assert_eq(names.length(), 1)
      assert_eq(names[0], "greet.Greeter")
    }
    _ => abort("expected a ServiceList response")
  }
}

///|
test "FileContainingSymbol returns the descriptor that decodes back to the file" {
  let refl = greet_reflection()
  let resp = refl.handle(
    encode_reflection_request(FileContainingSymbol("greet.Greeter")),
  )
  match decode_reflection_response(resp) {
    FileDescriptors(protos) => {
      assert_eq(protos.length(), 1)
      let file = @mpdesc.build_file(@mpdesc.decode_file_proto(protos[0][:]))
      assert_eq(file.path, greet_file().path)
      assert_eq(file.services[0].name, "Greeter")
    }
    _ => abort("expected a FileDescriptors response")
  }
}

///|
test "FileContainingSymbol resolves a message symbol too" {
  let refl = greet_reflection()
  let resp = refl.handle(
    encode_reflection_request(FileContainingSymbol("greet.HelloRequest")),
  )
  match decode_reflection_response(resp) {
    FileDescriptors(protos) =>
      assert_eq(@mpdesc.decode_file_proto(protos[0][:]).name, "greet.proto")
    _ => abort("expected a FileDescriptors response")
  }
}

///|
test "FileByFilename returns the named file" {
  let refl = greet_reflection()
  let resp = refl.handle(
    encode_reflection_request(FileByFilename("greet.proto")),
  )
  match decode_reflection_response(resp) {
    FileDescriptors(protos) =>
      assert_eq(@mpdesc.decode_file_proto(protos[0][:]).name, "greet.proto")
    _ => abort("expected a FileDescriptors response")
  }
}

///|
test "an unknown symbol yields NOT_FOUND (5)" {
  let refl = greet_reflection()
  let resp = refl.handle(
    encode_reflection_request(FileContainingSymbol("nope.Missing")),
  )
  match decode_reflection_response(resp) {
    ReflectionError(code, _) => assert_eq(code, 5)
    _ => abort("expected an error response")
  }
}

///|
test "an unknown filename yields NOT_FOUND (5)" {
  let refl = greet_reflection()
  let resp = refl.handle(
    encode_reflection_request(FileByFilename("nope.proto")),
  )
  match decode_reflection_response(resp) {
    ReflectionError(code, _) => assert_eq(code, 5)
    _ => abort("expected an error response")
  }
}

///|
test "an unsupported request arm yields UNIMPLEMENTED (12)" {
  let refl = greet_reflection()
  let resp = refl.handle(b"")
  match decode_reflection_response(resp) {
    ReflectionError(code, _) => assert_eq(code, 12)
    _ => abort("expected an error response")
  }
}

///|
test "a malformed request is answered, not raised" {
  let refl = greet_reflection()
  let resp = refl.handle(b"\x0a\x7f")
  match decode_reflection_response(resp) {
    ReflectionError(code, _) => assert_eq(code, 3)
    _ => abort("expected an error response")
  }
}

///|
test "from_files populates ReflectionService from a moonproto Files registry" {
  let reg = @mpreflect.Files::new()
  reg.register(greet_file())
  let refl = ReflectionService::from_files(reg)
  let resp = refl.handle(encode_reflection_request(ListServices("*")))
  match decode_reflection_response(resp) {
    ServiceList(names) => assert_eq(names, ["greet.Greeter"])
    _ => abort("expected ServiceList")
  }
}

///|
test "MUTATION: a corrupted descriptor length breaks the client-side decode" {
  let refl = greet_reflection()
  let resp = refl.handle(
    encode_reflection_request(FileContainingSymbol("greet.Greeter")),
  )
  let protos = match decode_reflection_response(resp) {
    FileDescriptors(p) => p
    _ => abort("expected a FileDescriptors response")
  }
  let good = protos[0]
  assert_eq(
    @mpdesc.build_file(@mpdesc.decode_file_proto(good[:])).services[0].name,
    "Greeter",
  )
  let arr = good.to_array()
  arr[1] = (0x7F).to_byte()
  let raised = try {
    let _ = @mpdesc.decode_file_proto(Bytes::from_array(arr)[:])
    false
  } catch {
    _ => true
  }
  assert_eq(raised, true)
}
