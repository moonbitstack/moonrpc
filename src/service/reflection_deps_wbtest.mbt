// Reflection answers a descriptor set whole: the file a client asked for and everything it
// imports, so the types in it resolve without a second round trip.

///|
fn two_files() -> (
  ReflectionService,
  @mpreflect.FileDescriptor,
  @mpreflect.FileDescriptor,
) {
  let id_field : @mpdesc.FieldDescriptorProto = {
    name: "value",
    number: 1,
    label: 1,
    type_code: 9,
    type_name: None,
    json_name: None,
    default_value: None,
    oneof_index: None,
    proto3_optional: false,
    packed_off: false,
    extendee: None,
    features: @mpdesc.features_auto,
    options: [],
  }
  let base = @mpdesc.build_file({
    name: "base.proto",
    package_name: "base",
    syntax: "proto3",
    message_type: [
      {
        name: "Id",
        field: [id_field],
        nested_type: [],
        enum_type: [],
        extension: [],
        oneof_decl: [],
        reserved_range: [],
        reserved_name: [],
        extension_range: [],
        map_entry: false,
        features: @mpdesc.features_auto,
        options: [],
      },
    ],
    enum_type: [],
    service: [],
    extension: [],
    dependency: [],
    public_dependency: [],
    edition: None,
    features: @mpdesc.features_auto,
    options: [],
  }) catch {
    _ => abort("base.proto failed")
  }
  let app = @mpdesc.build_file({
    name: "app.proto",
    package_name: "app",
    syntax: "proto3",
    message_type: [],
    enum_type: [],
    service: [
      {
        name: "App",
        methods: [
          {
            name: "Lookup",
            input_type: ".base.Id",
            output_type: ".base.Id",
            client_streaming: false,
            server_streaming: false,
          },
        ],
      },
    ],
    extension: [],
    dependency: ["base.proto"],
    public_dependency: [],
    edition: None,
    features: @mpdesc.features_auto,
    options: [],
  }) catch {
    _ => abort("app.proto failed")
  }
  let refl = ReflectionService::new()
  refl.add_file(base)
  refl.add_file(app)
  (refl, base, app)
}

///|
test "reflection: a symbol brings its file and every file it imports" {
  let (refl, _base, app) = two_files()
  let answer = refl.handle(
    encode_reflection_request(FileContainingSymbol("app.App")),
  )
  match decode_reflection_response(answer) {
    FileDescriptors(protos) => {
      assert_eq(protos.length(), 2)
      assert_eq(@mpdesc.decode_file_proto(protos[0][:]).name, "app.proto")
      assert_eq(@mpdesc.decode_file_proto(protos[1][:]).name, "base.proto")
      assert_eq(@mpdesc.decode_file_proto(protos[0][:]).name, app.path)
    }
    _ => abort("no descriptors for app.App")
  }
}

///|
test "reflection: a file by name brings its imports too" {
  let (refl, _base, _app) = two_files()
  let answer = refl.handle(
    encode_reflection_request(FileByFilename("app.proto")),
  )
  match decode_reflection_response(answer) {
    FileDescriptors(protos) => assert_eq(protos.length(), 2)
    _ => abort("no descriptors for app.proto")
  }
}

///|
test "reflection: a file with no imports is answered alone" {
  let (refl, _base, _app) = two_files()
  let answer = refl.handle(
    encode_reflection_request(FileByFilename("base.proto")),
  )
  match decode_reflection_response(answer) {
    FileDescriptors(protos) => assert_eq(protos.length(), 1)
    _ => abort("no descriptors for base.proto")
  }
}

///|
test "reflection: a known type declares no extensions, which is an empty list" {
  let (refl, _base, _app) = two_files()
  let answer = refl.handle(
    encode_reflection_request(AllExtensionNumbers("app.App")),
  )
  match decode_reflection_response(answer) {
    ExtensionNumbers(base, numbers) => {
      assert_eq(base, "app.App")
      assert_eq(numbers.length(), 0)
    }
    _ => abort("no extension numbers for app.App")
  }
}

///|
test "reflection: an extension query for something that is not there is NOT_FOUND" {
  let (refl, _base, _app) = two_files()
  for
    request in [
      FileContainingExtension("app.App", 100),
      AllExtensionNumbers("app.Missing"),
    ] {
    match
      decode_reflection_response(
        refl.handle(encode_reflection_request(request)),
      ) {
      ReflectionError(code, message) => {
        assert_eq(code, 5)
        assert_true(message.length() > 0)
      }
      _ => abort("an extension query answered as if it were found")
    }
  }
}

///|
test "reflection: the extension queries round-trip through the codec" {
  for
    request in [
      FileContainingExtension("app.App", 100),
      AllExtensionNumbers("app.App"),
    ] {
    let back = decode_reflection_request(encode_reflection_request(request))
    assert_eq(back == request, true)
  }
}
