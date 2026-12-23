// The descriptor model behind reflection (`moonbitstack/moonproto/desc`):
// `FieldDescriptorProto` / `DescriptorProto` / `MethodDescriptorProto` /
// `ServiceDescriptorProto` / `FileDescriptorProto`, each encoding to and
// decoding from its `descriptor.proto` wire form. This builds a whole
// `greet.proto`, round-trips it through the bytes, lists the symbols it
// defines, and packs it into a `FileDescriptorSet` — the form `protoc
// --descriptor_set_out` emits.
//
//     moon run src/examples/20-descriptors

///|
fn field(
  name : String,
  number : Int32,
  label : Int32,
  type_code : Int32,
) -> @desc.FieldDescriptorProto {
  {
    name,
    number,
    label,
    type_code,
    type_name: None,
    json_name: None,
    default_value: None,
    oneof_index: None,
    proto3_optional: false,
    packed_off: false,
    extendee: None,
    features: @desc.features_auto,
    options: [],
  }
}

///|
fn message(
  name : String,
  fields : Array[@desc.FieldDescriptorProto],
) -> @desc.DescriptorProto {
  {
    name,
    field: fields,
    nested_type: [],
    enum_type: [],
    extension: [],
    oneof_decl: [],
    reserved_range: [],
    reserved_name: [],
    extension_range: [],
    map_entry: false,
    features: @desc.features_auto,
    options: [],
  }
}

///|
fn run() -> Unit raise {
  let hello_request = message("HelloRequest", [
    field("name", 1, 1, 9),
    field("tags", 2, 3, 9),
  ])
  let hello_reply = message("HelloReply", [field("message", 1, 1, 9)])
  let greeter : @desc.ServiceDescriptorProto = {
    name: "Greeter",
    methods: [
      {
        name: "SayHello",
        input_type: ".greet.HelloRequest",
        output_type: ".greet.HelloReply",
        client_streaming: false,
        server_streaming: false,
      },
    ],
  }
  let file_proto : @desc.FileDescriptorProto = {
    name: "greet.proto",
    package_name: "greet",
    syntax: "proto3",
    message_type: [hello_request, hello_reply],
    enum_type: [],
    service: [greeter],
    extension: [],
    dependency: [],
    public_dependency: [],
    edition: None,
    features: @desc.features_auto,
    options: [],
  }
  let file = @desc.build_file(file_proto)

  // Encode the whole file, decode it straight back, and confirm the round-trip.
  let bytes = @desc.encode_file(file)
  let decoded = @desc.build_file(@desc.decode_file_proto(bytes[:]))
  println(
    "\{file.path}: \{bytes.length()} octets, round-trip \{@desc.file_source(decoded) == @desc.file_source(file)}",
  )
  println("symbols this file defines:")
  for sym in file.symbols() {
    println("  \{sym}")
  }
  println("services:")
  for svc in file.service_names() {
    println("  \{svc}")
  }

  // A FileDescriptorSet bundles several files (here, just one).
  let set = @desc.encode_file_set([file])
  let files = @desc.decode_file_set(set[:])
  println(
    "FileDescriptorSet: \{set.length()} octets, \{files.length()} file(s), first is \{files[0].path}",
  )
}

///|
#coverage.skip
fn main {
  run() catch {
    e => println("error: \{e}")
  }
}
