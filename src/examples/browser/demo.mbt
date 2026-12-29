// Browser glue for the moonrpc documentation site. Every function here is pure and
// runs on the JS backend: it exercises the real, shipped library — the protobuf
// writer and the two in-memory engines — so the showcase page demonstrates the
// library itself, not a reimplementation in JavaScript. The two entry points are
// `pub` functions; the JS backend exports them, and the page imports the module
// and calls them with plain strings, parsing the JSON they return.

///|
fn ascii(bs : Bytes) -> String {
  let buf = StringBuilder()
  for b in bs {
    buf.write_char((b.to_int() & 0xFF).unsafe_to_char())
  }
  buf.to_string()
}

///|
fn to_hex(bs : Bytes) -> String {
  let buf = StringBuilder()
  for b in bs {
    buf.write_string(hex2(b))
  }
  buf.to_string()
}

///|
fn hex2(b : Byte) -> String {
  let n = b.to_int() & 0xFF
  digits((n >> 4) & 0xF) + digits(n & 0xF)
}

///|
fn digits(n : Int32) -> String {
  match n {
    0 => "0"
    1 => "1"
    2 => "2"
    3 => "3"
    4 => "4"
    5 => "5"
    6 => "6"
    7 => "7"
    8 => "8"
    9 => "9"
    10 => "a"
    11 => "b"
    12 => "c"
    13 => "d"
    14 => "e"
    _ => "f"
  }
}

///|
fn from_hex(s : String) -> Bytes {
  let buf = Buffer()
  let arr = s.to_array()
  let mut i = 0
  while i + 1 < arr.length() {
    let hi = hexval(arr[i])
    let lo = hexval(arr[i + 1])
    buf.write_byte(((hi << 4) | lo).to_byte())
    i = i + 2
  }
  buf.to_bytes()
}

///|
fn hexval(c : Char) -> Int32 {
  if c >= '0' && c <= '9' {
    c.to_int() - '0'.to_int()
  } else if c >= 'a' && c <= 'f' {
    c.to_int() - 'a'.to_int() + 10
  } else if c >= 'A' && c <= 'F' {
    c.to_int() - 'A'.to_int() + 10
  } else {
    0
  }
}

///|
fn split_bar(s : String) -> Array[String] {
  let out : Array[String] = []
  let mut buf = StringBuilder()
  for c in s {
    if c == '|' {
      out.push(buf.to_string())
      buf = StringBuilder()
    } else {
      buf.write_char(c)
    }
  }
  out.push(buf.to_string())
  out
}

///|
fn split_comma(s : String) -> Array[String] {
  let out : Array[String] = []
  let mut buf = StringBuilder()
  for c in s {
    if c == ',' {
      out.push(buf.to_string())
      buf = StringBuilder()
    } else {
      buf.write_char(c)
    }
  }
  out.push(buf.to_string())
  out
}

///|
fn parse_int(s : String) -> Int32 {
  let mut n = 0
  let mut neg = false
  let mut started = false
  for c in s {
    if c == '-' && !started {
      neg = true
    } else if c >= '0' && c <= '9' {
      started = true
      n = n * 10 + (c.to_int() - '0'.to_int())
    } else {
      break
    }
  }
  if neg {
    -n
  } else {
    n
  }
}

///|
fn json_escape(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    if c == '"' {
      buf.write_string("\\\"")
    } else if c == '\\' {
      buf.write_string("\\\\")
    } else if c == '\n' {
      buf.write_string("\\n")
    } else if c == '\r' {
      buf.write_string("\\r")
    } else if c == '\t' {
      buf.write_string("\\t")
    } else if c.to_int() < 0x20 {
      // Raw protobuf reply bytes can contain control characters (the field
      // tag/length prefix); escape every control char so the result is valid JSON.
      buf.write_string("\\u00")
      buf.write_string(hex2((c.to_int() & 0xFF).to_byte()))
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

// -- message encode demo ----------------------------------------------------

///|
/// A demo message with four fields of different kinds, used by the showcase's
/// encoder panel: `name` (string 1), `count` (int32 2), `blob` (bytes 3),
/// `tags` (repeated string 4). Arguments arrive joined by `|`.
pub fn demo_encode_message(arg : String) -> String {
  let parts = split_bar(arg)
  let name = if parts.length() > 0 { parts[0] } else { "" }
  let count_s = if parts.length() > 1 { parts[1] } else { "0" }
  let blob_h = if parts.length() > 2 { parts[2] } else { "" }
  let tags_c = if parts.length() > 3 { parts[3] } else { "" }
  let count = parse_int(count_s)
  let blob = from_hex(blob_h)
  let tags = split_comma(tags_c)
  let w = @pb.Writer::new()
  if name != "" {
    w.string_(1, name)
  }
  if count != 0 {
    w.int32(2, count)
  }
  if blob.length() > 0 {
    w.bytes_(3, blob)
  }
  for t in tags {
    if t != "" {
      w.string_(4, t)
    }
  }
  let bytes = w.to_bytes()
  let fields : StringBuilder = StringBuilder()
  fields.write_string("[")
  let mut first = true
  let emit = fn(
    f : Int32,
    wire : String,
    tag : Int32,
    label : String,
    value : String,
  ) {
    if !first {
      fields.write_string(",")
    }
    first = false
    fields.write_string(
      "{\"f\":" +
      f.to_string() +
      ",\"wire\":\"" +
      wire +
      "\",\"tag\":" +
      tag.to_string() +
      ",\"name\":\"" +
      label +
      "\",\"value\":\"" +
      value +
      "\"}",
    )
  }
  if name != "" {
    emit(1, "LengthDelim", 10, "name", name)
  }
  if count != 0 {
    emit(2, "Varint", 16, "count", count_s)
  }
  if blob.length() > 0 {
    emit(3, "LengthDelim", 26, "blob", blob_h)
  }
  for t in tags {
    if t != "" {
      emit(4, "LengthDelim", 34, "tags", t)
    }
  }
  fields.write_string("]")
  "{\"hex\":\"" + to_hex(bytes) + "\",\"fields\":" + fields.to_string() + "}"
}

// -- in-memory engine run ---------------------------------------------------

///|
let greet_desc : @mpreflect.MessageDescriptor = {
  let f : @mpdesc.FieldDescriptorProto = {
    name: "text",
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
  let file = @mpdesc.build_file({
    name: "greet.proto",
    package_name: "demo",
    syntax: "proto3",
    message_type: [
      {
        name: "Greet",
        field: [f],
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
    _ => abort("demo greet desc failed")
  }
  file.messages[0]
}

///|
priv struct Greet {
  mut text : String
}

///|
fn Greet::new() -> Greet {
  { text: "", }
}

///|
priv struct GreetType {
  marker : Unit
}

///|
impl @mpreflect.MessageType for GreetType with fn new_message(self) {
  ignore(self.marker)
  Greet::new() as &@mpreflect.Message
}
