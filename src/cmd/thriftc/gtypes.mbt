// Code generation: one pair of read/write functions per container type, the codecs of
// every struct, and each service's registration and client. A field is then a single
// line, whatever its type — the nesting lives in the helper, once.

///|
fn moon_type(ty : TType) -> String {
  match ty {
    Bool => "Bool"
    Byte | I16 | I32 => "Int32"
    I64 => "Int64"
    Double => "Double"
    Str => "String"
    Binary => "Bytes"
    List(inner) => "Array[\{moon_type(inner)}]"
    Set(inner) => "Array[\{moon_type(inner)}]"
    Map(key, value) => "Map[\{moon_type(key)}, \{moon_type(value)}]"
    Named(name) => name
  }
}

///|
fn wire_type(ty : TType, enums : Array[String]) -> String {
  match ty {
    Bool => "@thrift.type_bool"
    Byte => "@thrift.type_byte"
    I16 => "@thrift.type_i16"
    I32 => "@thrift.type_i32"
    I64 => "@thrift.type_i64"
    Double => "@thrift.type_double"
    Str | Binary => "@thrift.type_string"
    List(_) => "@thrift.type_list"
    Set(_) => "@thrift.type_set"
    Map(_, _) => "@thrift.type_map"
    Named(name) =>
      if enums.contains(name) {
        "@thrift.type_i32"
      } else {
        "@thrift.type_struct"
      }
  }
}

///|
fn mangle(ty : TType) -> String {
  match ty {
    Bool => "bool"
    Byte => "byte"
    I16 => "i16"
    I32 => "i32"
    I64 => "i64"
    Double => "double"
    Str => "string"
    Binary => "binary"
    List(inner) => "list_" + mangle(inner)
    Set(inner) => "set_" + mangle(inner)
    Map(key, value) => "map_" + mangle(key) + "_" + mangle(value)
    Named(name) => name
  }
}

///|
/// The statement that writes `expr`, whose type is `ty`, to `proto`.
fn write_of(ty : TType, expr : String, enums : Array[String]) -> String {
  match ty {
    Bool => "proto.write_bool(\{expr})"
    Byte => "proto.write_byte(\{expr})"
    I16 => "proto.write_i16(\{expr})"
    I32 => "proto.write_i32(\{expr})"
    I64 => "proto.write_i64(\{expr})"
    Double => "proto.write_double(\{expr})"
    Str => "proto.write_string(\{expr})"
    Binary => "proto.write_bytes(\{expr})"
    Named(name) =>
      if enums.contains(name) {
        "proto.write_i32(\{expr}.to_i32())"
      } else {
        "\{expr}.encode(proto)"
      }
    _ => "write_\{mangle(ty)}(proto, \{expr})"
  }
}

///|
/// The expression that reads one value of `ty` from `proto`.
fn read_of(ty : TType, enums : Array[String]) -> String {
  match ty {
    Bool => "proto.read_bool()"
    Byte => "proto.read_byte()"
    I16 => "proto.read_i16()"
    I32 => "proto.read_i32()"
    I64 => "proto.read_i64()"
    Double => "proto.read_double()"
    Str => "proto.read_string()"
    Binary => "proto.read_bytes()"
    Named(name) =>
      if enums.contains(name) {
        "\{name}::from_i32(proto.read_i32())"
      } else {
        "\{name}::decode(proto)"
      }
    _ => "read_\{mangle(ty)}(proto)"
  }
}

///|
fn default_of(ty : TType, enums : Array[Enum]) -> String {
  match ty {
    Bool => "false"
    Byte | I16 | I32 => "0"
    I64 => "0L"
    Double => "0.0"
    Str => "\"\""
    Binary => "b\"\""
    List(inner) => "([] : Array[\{moon_type(inner)}])"
    Set(inner) => "([] : Array[\{moon_type(inner)}])"
    Map(key, value) => "(Map([]) : Map[\{moon_type(key)}, \{moon_type(value)}])"
    Named(name) =>
      match find_enum(enums, name) {
        Some(e) =>
          if e.values.length() > 0 {
            "\{name}::\{e.values[0].0}"
          } else {
            "\{name}::from_i32(0)"
          }
        None => "\{name}::default()"
      }
  }
}

///|
fn find_enum(enums : Array[Enum], name : String) -> Enum? {
  for item in enums {
    if item.name == name {
      return Some(item)
    }
  }
  None
}

///|
/// The empty array or map a reader starts from.
fn empty_of(ty : TType) -> String {
  match ty {
    List(inner) => "([] : Array[\{moon_type(inner)}])"
    Set(inner) => "([] : Array[\{moon_type(inner)}])"
    Map(key, value) => "(Map([]) : Map[\{moon_type(key)}, \{moon_type(value)}])"
    _ => "?"
  }
}

///|
struct Emitter {
  out : Array[String]
}

///|
fn Emitter::line(self : Emitter, indent : Int32, text : String) -> Unit {
  let mut pad = ""
  for _ in 0..<indent {
    pad = pad + "  "
  }
  self.out.push(pad + text + "\n")
}

///|
fn Emitter::blank(self : Emitter) -> Unit {
  self.out.push("\n")
}

///|
fn Emitter::text(self : Emitter) -> String {
  self.out.join("")
}

// ---------------------------------------------------------------- containers

///|
fn walk_types(
  ty : TType,
  seen : Map[String, TType],
  order : Array[String],
) -> Unit {
  let add = () => {
    let key = mangle(ty)
    if seen.get(key) is None {
      seen[key] = ty
      order.push(key)
    }
  }
  match ty {
    List(inner) | Set(inner) => {
      walk_types(inner, seen, order)
      add()
    }
    Map(key, value) => {
      walk_types(key, seen, order)
      walk_types(value, seen, order)
      add()
    }
    _ => ()
  }
}

///|
/// Every container type reachable from the document, once each, sorted so the output
/// does not depend on the order the file happened to mention them in.
fn collect_containers(doc : Linked) -> Array[TType] {
  let seen : Map[String, TType] = Map([])
  let order : Array[String] = []
  for s in doc.structs {
    for f in s.fields {
      walk_types(f.ty, seen, order)
    }
  }
  for service in doc.services {
    for func in service.functions {
      for param in func.params {
        walk_types(param.ty, seen, order)
      }
      match func.ret {
        Some(ty) => walk_types(ty, seen, order)
        None => ()
      }
    }
  }
  order.sort()
  order.map(key => seen.get(key).unwrap())
}

///|
fn emit_container(e : Emitter, ty : TType, enums : Array[String]) -> Unit {
  let name = mangle(ty)
  let moon = moon_type(ty)
  match ty {
    List(inner) | Set(inner) => {
      e.line(
        0,
        "pub fn write_\{name}(proto : &@thrift.Protocol, value : \{moon}) -> Unit {",
      )
      e.line(
        1,
        "proto.write_list_begin(\{wire_type(ty, enums)}, value.length())",
      )
      e.line(1, "for item in value {")
      e.line(2, write_of(inner, "item", enums))
      e.line(1, "}")
      e.line(0, "}")
      e.blank()
      e.line(
        0,
        "pub fn read_\{name}(proto : &@thrift.Protocol) -> \{moon} raise @thrift.ThriftError {",
      )
      e.line(1, "let (elem_type, size) = proto.read_list_begin()")
      e.line(1, "ignore(elem_type)")
      e.line(1, "let out : \{moon} = \{empty_of(ty)}")
      e.line(1, "for _ in 0..<size {")
      e.line(2, "out.push(\{read_of(inner, enums)})")
      e.line(1, "}")
      e.line(1, "out")
      e.line(0, "}")
      e.blank()
    }
    Map(key, value) => {
      e.line(
        0,
        "pub fn write_\{name}(proto : &@thrift.Protocol, value : \{moon}) -> Unit {",
      )
      e.line(
        1,
        "proto.write_map_begin(\{wire_type(key, enums)}, \{wire_type(value, enums)}, value.length())",
      )
      e.line(1, "for key, item in value {")
      e.line(2, write_of(key, "key", enums))
      e.line(2, write_of(value, "item", enums))
      e.line(1, "}")
      e.line(0, "}")
      e.blank()
      e.line(
        0,
        "pub fn read_\{name}(proto : &@thrift.Protocol) -> \{moon} raise @thrift.ThriftError {",
      )
      e.line(1, "let (key_type, value_type, size) = proto.read_map_begin()")
      e.line(1, "ignore(key_type)")
      e.line(1, "ignore(value_type)")
      e.line(1, "let out : \{moon} = \{empty_of(ty)}")
      e.line(1, "for _ in 0..<size {")
      e.line(2, "let key = \{read_of(key, enums)}")
      e.line(2, "out[key] = \{read_of(value, enums)}")
      e.line(1, "}")
      e.line(1, "out")
      e.line(0, "}")
      e.blank()
    }
    _ => ()
  }
}

// ---------------------------------------------------------------- declarations

///|
fn emit_enum(e : Emitter, item : Enum) -> Unit {
  e.line(0, "pub(all) enum \{item.name} {")
  for value in item.values {
    e.line(1, "\{value.0}")
  }
  e.line(0, "}")
  e.blank()
  e.line(
    0,
    "pub impl Eq for \{item.name} with fn equal(self : \{item.name}, other : \{item.name}) -> Bool {",
  )
  e.line(1, "self.to_i32() == other.to_i32()")
  e.line(0, "}")
  e.blank()
  e.line(
    0,
    "pub impl Eq for \{item.name} with fn not_equal(self : \{item.name}, other : \{item.name}) -> Bool {",
  )
  e.line(1, "self.to_i32() != other.to_i32()")
  e.line(0, "}")
  e.blank()
  e.line(0, "pub fn \{item.name}::to_i32(self : \{item.name}) -> Int32 {")
  e.line(1, "match self {")
  for value in item.values {
    e.line(2, "\{value.0} => \{value.1}")
  }
  e.line(1, "}")
  e.line(0, "}")
  e.blank()
  e.line(
    0,
    "pub fn \{item.name}::from_i32(value : Int32) -> \{item.name} raise @thrift.ThriftError {",
  )
  e.line(1, "match value {")
  for value in item.values {
    e.line(2, "\{value.1} => \{value.0}")
  }
  e.line(2, "other => raise @thrift.BadType(other)")
  e.line(1, "}")
  e.line(0, "}")
  e.blank()
}
