// TJSONProtocol: Thrift's second wire format, the text one. A message is a JSON array
// `[1,"ping",1,7,{...}]`; a struct is an object keyed by field id whose every value is
// another object naming its own type, `{"1":{"str":"hi"}}`; a list is `["i32",2,1,2]` and a
// map `["str","i32",1,{"k":9}]`, with the element types in front.
//
// A text format needs two things a binary one does not: where the commas and colons go, and
// where a container ends. The first is a stack of contexts, as the reference implementation
// has. The second is here a count: a list knows how many elements it declared, so its `]` is
// written — and read — the moment the last element is, and a caller that never asks for the
// end of a list still gets a well-formed message. A struct has no count, so it ends where a
// reader sees `}` in front of the next field.

///|
/// Where a value is being written (or read): at the top, after a list's `[` and before its
/// first element, between a list's elements, after an object's `{` and before its first key,
/// between an object's members, and at the colon of a member.
priv enum Shape {
  Top
  ListFirst
  List
  ObjFirst
  ObjKey
  ObjValue
}

///|
/// What kind of container a closer counts.
priv enum Tally {
  /// A list or set, one element at a time.
  Items
  /// A map's entry object, two values per entry.
  Entries
}

///|
/// A container that ends itself once its declared contents have gone by.
priv struct Closer {
  depth : Int32
  tally : Tally
  mut remaining : Int32
}

///|
/// A JSON-protocol reader and writer over one message.
struct Json {
  mut data : Bytes
  mut off : Int32
  mut out : @buffer.Buffer
  // The contexts of what is being written and what is being read. They are separate because a
  // protocol object writes a reply while the request it read is still on its stack: the
  // processor reads a call and answers it without a second `reset`.
  mut dump : Array[Shape]
  mut parse : Array[Shape]
  mut dump_closers : Array[Closer]
  mut parse_closers : Array[Closer]
  // The `{`-objects a field opened and whose `}` is still owed, as the depth each was opened
  // at. The contract has no `write_field_end`, so the close goes out with whatever comes next:
  // the following field, or the end of the struct. The depth is what keeps a field of a nested
  // struct from closing its grandparent's field — only the object at the current depth is the
  // one the next field ends. The reading side is the same, one value behind.
  mut open_fields : Array[Int32]
  mut read_fields : Array[Int32]
}

///|
/// The version word a JSON message opens with.
let json_version : Int32 = 1

///|
pub fn Json::new(input : Bytes) -> Json {
  {
    data: input,
    off: 0,
    out: @buffer.Buffer(),
    dump: [Top],
    parse: [Top],
    dump_closers: [],
    parse_closers: [],
    open_fields: [],
    read_fields: [],
  }
}

///|
pub impl Protocol for Json with fn reset(self, input) {
  self.data = input
  self.off = 0
  self.out = @buffer.Buffer()
  self.dump = [Top]
  self.parse = [Top]
  self.dump_closers = []
  self.parse_closers = []
  self.open_fields = []
  self.read_fields = []
}

///|
pub impl Protocol for Json with fn output(self) {
  self.out.to_bytes()
}

// -- writing ----------------------------------------------------------------

///|
/// The punctuation in front of a value: a comma between list elements or object members, a
/// colon before a member's value.
fn Json::pre(self : Json) -> Unit {
  match self.dump[self.dump.length() - 1] {
    List | ObjKey => self.out.write_byte(b',')
    ObjValue => self.out.write_byte(b':')
    _ => ()
  }
}

///|
/// Move the writer on past the value it just wrote, and close whatever that value completed.
fn Json::post(self : Json) -> Unit {
  advance(self.dump)
  self.close_finished()
}

///|
fn advance(stack : Array[Shape]) -> Unit {
  let last = stack.length() - 1
  match stack[last] {
    ListFirst => stack[last] = List
    ObjFirst | ObjKey => stack[last] = ObjValue
    ObjValue => stack[last] = ObjKey
    _ => ()
  }
}

///|
/// Count the value that just went out against the container it belongs to, and write the end
/// of every container whose last value that was.
fn Json::close_finished(self : Json) -> Unit {
  for ;; {
    let closer = match self.dump_closers.last() {
      Some(c) => c
      None => break
    }
    if closer.depth != self.dump.length() - 1 {
      break
    }
    let arrived = match closer.tally {
      Items => self.dump[self.dump.length() - 1] is List
      Entries => self.dump[self.dump.length() - 1] is ObjKey
    }
    if !arrived {
      break
    }
    closer.remaining = closer.remaining - 1
    if closer.remaining > 0 {
      break
    }
    ignore(self.dump_closers.pop())
    match closer.tally {
      Items => {
        self.out.write_byte(b']')
        ignore(self.dump.pop())
      }
      Entries => {
        self.out.write_byte(b'}')
        ignore(self.dump.pop())
        self.out.write_byte(b']')
        ignore(self.dump.pop())
      }
    }
    advance(self.dump)
  }
}

///|
fn Json::begin_object(self : Json) -> Unit {
  self.pre()
  self.out.write_byte(b'{')
  self.dump.push(ObjFirst)
}

///|
fn Json::end_object(self : Json) -> Unit {
  self.out.write_byte(b'}')
  ignore(self.dump.pop())
  self.post()
}

///|
fn Json::in_key(self : Json) -> Bool {
  match self.dump[self.dump.length() - 1] {
    ObjFirst | ObjKey => true
    _ => false
  }
}

///|
fn Json::value_i64(self : Json, value : Int64) -> Unit {
  self.pre()
  // A member's key is a string in JSON even when the protocol makes it a number, so a field id
  // and an integer map key are written quoted.
  if self.in_key() {
    self.out.write_byte(b'"')
    self.out.write_string_utf8(value.to_string())
    self.out.write_byte(b'"')
  } else {
    self.out.write_string_utf8(value.to_string())
  }
  self.post()
}

///|
/// A quoted JSON string, escaped the way the reference implementation escapes it.
fn Json::quoted(self : Json, text : String) -> Unit {
  self.out.write_byte(b'"')
  self.escape(text)
  self.out.write_byte(b'"')
}

///|
/// A string as a JSON string body. `<`, `>` and `&` are escaped because the reference
/// implementation escapes them, and a message carrying one has to be byte-identical to its
/// output for the two to be compared.
fn Json::escape(self : Json, text : String) -> Unit {
  for ch in text {
    match ch {
      '"' => self.out.write_string_utf8("\\\"")
      '\\' => self.out.write_string_utf8("\\\\")
      '\n' => self.out.write_string_utf8("\\n")
      '\r' => self.out.write_string_utf8("\\r")
      '\t' => self.out.write_string_utf8("\\t")
      '\u{08}' => self.out.write_string_utf8("\\b")
      '\u{0C}' => self.out.write_string_utf8("\\f")
      '<' => self.out.write_string_utf8("\\u003c")
      '>' => self.out.write_string_utf8("\\u003e")
      '&' => self.out.write_string_utf8("\\u0026")
      '\u{2028}' => self.out.write_string_utf8("\\u2028")
      '\u{2029}' => self.out.write_string_utf8("\\u2029")
      c =>
        if c.to_int() < 0x20 {
          self.out.write_string_utf8(six_digit_escape(c))
        } else {
          self.out.write_char_utf8(c)
        }
    }
  }
}

///|
/// `\u001f`-style for a control character.
fn six_digit_escape(ch : Char) -> String {
  let value = ch.to_int()
  let hi = hex_char((value >> 4) & 0xF)
  let lo = hex_char(value & 0xF)
  "\\u00" + hi.to_string() + lo.to_string()
}

///|
/// A type's name in the protocol's vocabulary.
fn type_name(type_ : Int32) -> String {
  match type_ {
    t if t == type_bool => "tf"
    t if t == type_byte => "i8"
    t if t == type_i16 => "i16"
    t if t == type_i32 => "i32"
    t if t == type_i64 => "i64"
    t if t == type_double => "dbl"
    t if t == type_string => "str"
    t if t == type_struct => "rec"
    t if t == type_map => "map"
    t if t == type_set => "set"
    t if t == type_list => "lst"
    t if t == type_uuid => "uid"
    other =>
      abort("this protocol does not define the type " + other.to_string())
  }
}

///|
/// The type id a protocol name stands for.
fn type_of_name(name : String) -> Int32 raise ThriftError {
  match name {
    "tf" => type_bool
    "i8" => type_byte
    "i16" => type_i16
    "i32" => type_i32
    "i64" => type_i64
    "dbl" => type_double
    "str" => type_string
    "rec" => type_struct
    "map" => type_map
    "set" => type_set
    "lst" => type_list
    "uid" => type_uuid
    other =>
      raise Unsupported("this protocol does not define the type " + other)
  }
}

///|
/// Close the field object still owed at this depth, if any: the `}` after a field's value.
fn Json::close_field(self : Json) -> Unit {
  match self.open_fields.last() {
    Some(depth) if depth == self.dump.length() => {
      ignore(self.open_fields.pop())
      self.end_object()
    }
    _ => ()
  }
}

///|
pub impl Protocol for Json with fn write_message_begin(self, name, kind, seqid) {
  self.pre()
  self.out.write_byte(b'[')
  self.dump.push(ListFirst)
  self.value_i64(json_version.to_int64())
  self.pre()
  self.quoted(name)
  self.post()
  self.value_i64(kind.to_int64())
  self.value_i64(seqid.to_int64())
}

///|
pub impl Protocol for Json with fn write_message_end(self) {
  self.out.write_byte(b']')
  ignore(self.dump.pop())
  self.post()
}

///|
pub impl Protocol for Json with fn write_struct_begin(self, name) {
  ignore(name)
  self.begin_object()
}

///|
pub impl Protocol for Json with fn write_struct_end(self) {
  self.close_field()
  self.end_object()
}

///|
pub impl Protocol for Json with fn write_field_begin(self, type_, id) {
  self.close_field()
  self.value_i64(id.to_int64())
  self.begin_object()
  self.pre()
  self.quoted(type_name(type_))
  self.post()
  self.open_fields.push(self.dump.length())
}

///|
pub impl Protocol for Json with fn write_field_stop(self) {
  ignore(self)
}

///|
pub impl Protocol for Json with fn write_bool(self, value) {
  self.value_i64(if value { 1L } else { 0L })
}

///|
pub impl Protocol for Json with fn write_byte(self, value) {
  self.value_i64(value.to_int64())
}

///|
pub impl Protocol for Json with fn write_i16(self, value) {
  self.value_i64(value.to_int64())
}

///|
pub impl Protocol for Json with fn write_i32(self, value) {
  self.value_i64(value.to_int64())
}
