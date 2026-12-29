///|
async fn check(
  client : @net.ThriftClient,
  proto : &@thrift.Protocol,
) -> Unit raise @thrift.ThriftError {
  let mut seqid = 0
  let next = () => {
    seqid = seqid + 1
    seqid
  }
  // testVoid: the result struct is empty — a STOP and nothing else — so there is no field
  // 0 to read. `request` stops after the message header, which is the whole answer.
  @thrift.request(client, proto, "testVoid", next(), _ => ())
  let thing = @thrift.call(
    client,
    proto,
    "testString",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_string, 1)
      proto.write_string("thing")
    },
    proto => proto.read_string(),
  )
  expect("testString", "thing", thing)

  for value in [true, false] {
    let echoed = @thrift.call(
      client,
      proto,
      "testBool",
      next(),
      proto => {
        proto.write_field_begin(@thrift.type_bool, 1)
        proto.write_bool(value)
      },
      proto => proto.read_bool(),
    )
    expect("testBool", value, echoed)
  }

  let byte = @thrift.call(
    client,
    proto,
    "testByte",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_byte, 1)
      proto.write_byte(42)
    },
    proto => proto.read_byte(),
  )
  expect("testByte", 42, byte)

  let i32 = @thrift.call(
    client,
    proto,
    "testI32",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_i32, 1)
      proto.write_i32(4242)
    },
    proto => proto.read_i32(),
  )
  expect("testI32", 4242, i32)

  let i64 = @thrift.call(
    client,
    proto,
    "testI64",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_i64, 1)
      proto.write_i64(424242L)
    },
    proto => proto.read_i64(),
  )
  expect("testI64", 424242L, i64)

  let double = @thrift.call(
    client,
    proto,
    "testDouble",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_double, 1)
      proto.write_double(42.42)
    },
    proto => proto.read_double(),
  )
  expect("testDouble", 42.42, double)

  // Every byte value, so a reader that sign-extends a byte, or swaps one, is caught.
  let mut binary = b""
  for n in 0..<256 {
    binary = binary + b"\{n.to_byte()}"
  }
  let echoed_binary = @thrift.call(
    client,
    proto,
    "testBinary",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_string, 1)
      proto.write_bytes(binary)
    },
    proto => proto.read_bytes(),
  )
  expect("testBinary", binary, echoed_binary)

  let uuid = b"\x00\x11\x22\x33\x44\x55\x66\x77\x88\x99\xaa\xbb\xcc\xdd\xee\xff"
  let echoed_uuid = @thrift.call(
    client,
    proto,
    "testUuid",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_uuid, 1)
      proto.write_uuid(uuid)
    },
    proto => proto.read_uuid(),
  )
  expect("testUuid", uuid, echoed_uuid)

  let xtruct = {
    string_thing: "thing",
    byte_thing: 42,
    i32_thing: 4242,
    i64_thing: 424242L,
  }
  let echoed_xtruct = @thrift.call(
    client,
    proto,
    "testStruct",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_struct, 1)
      write_xtruct(proto, xtruct)
    },
    proto => read_xtruct(proto),
  )
  expect_struct("testStruct", xtruct == echoed_xtruct)

  let nested = { byte_thing: 0, struct_thing: xtruct, i32_thing: 0, }
  let echoed_nested = @thrift.call(
    client,
    proto,
    "testNest",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_struct, 1)
      write_xtruct2(proto, nested)
    },
    proto => read_xtruct2(proto),
  )
  expect_struct("testNest", nested == echoed_nested)

  let map = Map([(1, 2), (3, 4), (5, 42)])
  let echoed_map = @thrift.call(
    client,
    proto,
    "testMap",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_map, 1)
      write_i32_map(proto, map)
    },
    proto => read_i32_map(proto),
  )
  expect("testMap", map.length(), echoed_map.length())
  for key, value in map {
    expect("testMap[\{key}]", value, echoed_map[key])
  }

  let string_map = Map([("a", "2"), ("b", "blah"), ("some", "thing")])
  let echoed_string_map = @thrift.call(
    client,
    proto,
    "testStringMap",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_map, 1)
      proto.write_map_begin(
        @thrift.type_string,
        @thrift.type_string,
        string_map.length(),
      )
      for key, value in string_map {
        proto.write_string(key)
        proto.write_string(value)
      }
    },
    proto => read_string_map(proto),
  )
  expect("testStringMap", string_map, echoed_string_map)

  // A set comes back in whatever order the server keeps it, so it is compared as one.
  let set = [1, 2, 42]
  let echoed_set = @thrift.call(
    client,
    proto,
    "testSet",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_set, 1)
      proto.write_set_begin(@thrift.type_i32, set.length())
      for item in set {
        proto.write_i32(item)
      }
    },
    proto => read_i32_set(proto),
  )
  expect("testSet", set.length(), echoed_set.length())
  for item in set {
    expect("testSet holds \{item}", true, echoed_set.contains(item))
  }

  let list = [1, 2, 42]
  let echoed_list = @thrift.call(
    client,
    proto,
    "testList",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_list, 1)
      write_i32_list(proto, @thrift.type_i32, list)
    },
    proto => read_i32_list(proto),
  )
  expect("testList", list, echoed_list)

  // Numberz TWO is 2; the enum travels as its number and nothing else.
  let numberz = @thrift.call(
    client,
    proto,
    "testEnum",
    next(),
    proto => {
      proto.write_field_begin(@thrift.type_i32, 1)
      proto.write_i32(2)
    },
    proto => proto.read_i32(),
  )
  expect("testEnum", 2, numberz)

  check_extra(client, proto, next)
}
