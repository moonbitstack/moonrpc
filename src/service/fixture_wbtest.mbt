///|
/// The descriptor of a `greet` service with one unary method and its two messages.
fn greet_file() -> @mpreflect.FileDescriptor {
  let f = (name : String, number : Int32, type_code : Int32) => @mpdesc.FieldDescriptorProto::{
    name,
    number,
    label: 1,
    type_code,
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
  let m = (name : String, fields : Array[@mpdesc.FieldDescriptorProto]) => @mpdesc.DescriptorProto::{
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
    features: @mpdesc.features_auto,
    options: [],
  }
  let proto : @mpdesc.FileDescriptorProto = {
    name: "greet.proto",
    package_name: "greet",
    syntax: "proto3",
    message_type: [
      m("HelloRequest", [f("name", 1, 9)]),
      m("HelloReply", [f("message", 1, 9)]),
    ],
    enum_type: [],
    service: [
      {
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
      },
    ],
    extension: [],
    dependency: [],
    public_dependency: [],
    edition: None,
    features: @mpdesc.features_auto,
    options: [],
  }
  @mpdesc.build_file(proto) catch {
    _ => abort("greet_file failed")
  }
}
