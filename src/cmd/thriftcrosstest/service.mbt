// The service side of Apache Thrift's cross test: `ThriftTest`, the twenty-three methods
// `test/ThriftTest.thrift` declares, written against `Protocol` so one processor answers
// in the binary and in the compact protocol.
//
// Every method echoes what it was given, with the three exceptions the reference servers
// make — `testMapMap` and `testInsanity` answer a fixed shape, `testMulti` answers an
// `Xtruct` built from its arguments — so a client on the other end of the socket is
// checking the wire, not this file's arithmetic.

///|
/// Read a call's arguments to the end of the struct. `take` is handed each field's id and
/// type and answers for the ones it knows; anything else is skipped, which is what lets a
/// newer client send a field this service never heard of.
fn read_args(
  proto : &@thrift.Protocol,
  take : (Int32, Int32) -> Unit raise @thrift.ThriftError,
) -> Unit raise @thrift.ThriftError {
  for ;; {
    let (field_type, field_id) = proto.read_field_begin()
    if field_type == @thrift.type_stop {
      return
    }
    take(field_id, field_type)
  }
}

///|
fn read_i32_map(
  proto : &@thrift.Protocol,
) -> Map[Int32, Int32] raise @thrift.ThriftError {
  let (_, _, size) = proto.read_map_begin()
  let out : Map[Int32, Int32] = Map([])
  for _ in 0..<size {
    let key = proto.read_i32()
    out[key] = proto.read_i32()
  }
  out
}

///|
fn write_i32_map(proto : &@thrift.Protocol, value : Map[Int32, Int32]) -> Unit {
  proto.write_map_begin(@thrift.type_i32, @thrift.type_i32, value.length())
  for key, item in value {
    proto.write_i32(key)
    proto.write_i32(item)
  }
}

///|
fn read_string_map(
  proto : &@thrift.Protocol,
) -> Map[String, String] raise @thrift.ThriftError {
  let (_, _, size) = proto.read_map_begin()
  let out : Map[String, String] = Map([])
  for _ in 0..<size {
    let key = proto.read_string()
    out[key] = proto.read_string()
  }
  out
}

///|
fn read_i32_set(
  proto : &@thrift.Protocol,
) -> Array[Int32] raise @thrift.ThriftError {
  let (_, size) = proto.read_set_begin()
  let out : Array[Int32] = []
  for _ in 0..<size {
    out.push(proto.read_i32())
  }
  out
}

///|
fn read_i32_list(
  proto : &@thrift.Protocol,
) -> Array[Int32] raise @thrift.ThriftError {
  let (_, size) = proto.read_list_begin()
  let out : Array[Int32] = []
  for _ in 0..<size {
    out.push(proto.read_i32())
  }
  out
}

///|
fn write_i32_list(
  proto : &@thrift.Protocol,
  type_ : Int32,
  value : Array[Int32],
) -> Unit {
  proto.write_list_begin(type_, value.length())
  for item in value {
    proto.write_i32(item)
  }
}
