///|
/// An integer as a value.
fn Json::read_int(self : Json) -> Int64 raise ThriftError {
  self.read_pre()
  let value = self.token_int()
  self.read_post()
  value
}

///|
/// An integer the protocol writes bare in a value position and quoted where JSON demands a
/// string — a field id, or a map's key.
fn Json::token_int(self : Json) -> Int64 raise ThriftError {
  self.skip_space()
  if self.off >= self.data.length() {
    raise Truncated
  }
  let quoted = self.data[self.off] == b'"'
  if quoted {
    self.off = self.off + 1
  }
  let start = self.off
  while self.off < self.data.length() {
    let byte = self.data[self.off]
    if byte == b'-' ||
      byte == b'+' ||
      (byte >= b'0' && byte <= b'9') ||
      byte == b'.' ||
      byte == b'e' ||
      byte == b'E' {
      self.off = self.off + 1
    } else {
      break
    }
  }
  if self.off == start {
    raise Malformed("expected a number at " + start.to_string())
  }
  let text = @utf8.decode_lossy(self.data[start:self.off])
  if quoted {
    if self.off >= self.data.length() {
      raise Truncated
    }
    if self.data[self.off] != b'"' {
      raise Malformed(
        "expected the end of a quoted number at " + self.off.to_string(),
      )
    }
    self.off = self.off + 1
  }
  @string.parse_int64(text[:]) catch {
    _ => raise Malformed("not an integer: " + text)
  }
}

///|
pub impl Protocol for Json with fn read_message_begin(self) {
  self.read_pre()
  self.expect(b'[')
  self.parse.push(ListFirst)
  let version = self.read_int().to_int()
  if version != json_version {
    raise BadVersion(version)
  }
  let name = self.read_text()
  let kind = self.read_int().to_int()
  let seqid = self.read_int().to_int()
  (name, kind, seqid)
}

///|
pub impl Protocol for Json with fn read_message_end(self) {
  self.expect(b']')
  ignore(self.parse.pop())
  self.read_post()
}

///|
pub impl Protocol for Json with fn read_struct_begin(self) {
  self.begin_read_object()
}

///|
pub impl Protocol for Json with fn consumed(self) {
  self.off
}

///|
/// Nothing to do: the `read_field_begin` that reported the end of this struct has already
/// consumed its `}`. A caller that still asks for the end finds the stream where it belongs
/// rather than one byte past it.
pub impl Protocol for Json with fn read_struct_end(self) {
  ignore(self)
}

///|
pub impl Protocol for Json with fn read_field_begin(self) {
  self.close_read_field()
  match self.peek() {
    None => raise Truncated
    Some(b'}') => {
      // The end of this struct: its `}` goes with the report, so the enclosing container — a
      // field object, a list, or the message itself — is where the cursor now stands.
      self.expect(b'}')
      ignore(self.parse.pop())
      self.read_post()
      (type_stop, 0)
    }
    Some(_) => {
      self.read_pre()
      let id = self.token_int().to_int()
      self.read_post()
      self.begin_read_object()
      let name = self.token_text()
      self.read_post()
      let type_ = type_of_name(name)
      self.read_fields.push(self.parse.length())
      (type_, id)
    }
  }
}

///|
pub impl Protocol for Json with fn read_bool(self) {
  self.read_int() != 0L
}

///|
pub impl Protocol for Json with fn read_byte(self) {
  self.read_int().to_int()
}

///|
pub impl Protocol for Json with fn read_i16(self) {
  self.read_int().to_int()
}

///|
pub impl Protocol for Json with fn read_i32(self) {
  self.read_int().to_int()
}

///|
pub impl Protocol for Json with fn read_i64(self) {
  self.read_int()
}

///|
pub impl Protocol for Json with fn read_double(self) {
  self.read_pre()
  if self.peek() == Some(b'"') {
    self.off = self.off + 1
    let start = self.off
    while self.off < self.data.length() && self.data[self.off] != b'"' {
      self.off = self.off + 1
    }
    if self.off >= self.data.length() {
      raise Truncated
    }
    let text = @utf8.decode_lossy(self.data[start:self.off])
    self.off = self.off + 1
    self.read_post()
    return match text {
      "NaN" => @double.not_a_number
      "Infinity" => @double.infinity
      "-Infinity" => @double.neg_infinity
      other =>
        raise Malformed("this protocol does not define the double " + other)
    }
  }
  let start = self.off
  while self.off < self.data.length() {
    let byte = self.data[self.off]
    if (byte >= b'0' && byte <= b'9') ||
      byte == b'-' ||
      byte == b'+' ||
      byte == b'.' ||
      byte == b'e' ||
      byte == b'E' {
      self.off = self.off + 1
    } else {
      break
    }
  }
  let text = @utf8.decode_lossy(self.data[start:self.off])
  self.read_post()
  @string.parse_double(text[:]) catch {
    _ => raise Malformed("not a double: " + text)
  }
}

///|
pub impl Protocol for Json with fn read_string(self) {
  self.read_text()
}

///|
pub impl Protocol for Json with fn read_bytes(self) {
  let text = self.read_text()
  @base64.decode(text[:]) catch {
    _ => raise Malformed("not base64")
  }
}

///|
/// Sixteen bytes from the canonical text form.
pub impl Protocol for Json with fn read_uuid(self) {
  let text = self.read_text()
  if text.length() != 36 {
    raise Malformed("a uuid is thirty-six characters")
  }
  let out = Array::make(16, b'\x00')
  let mut at = 0
  let mut i = 0
  while i < 36 {
    if i == 8 || i == 13 || i == 18 || i == 23 {
      if text[i] != '-' {
        raise Malformed("a uuid is dashed every four bytes")
      }
      i = i + 1
      continue
    }
    let hi = hex_of(text[i].to_int())
    let lo = hex_of(text[i + 1].to_int())
    out[at] = ((hi << 4) | lo).to_byte()
    at = at + 1
    i = i + 2
  }
  Bytes::from_array(out)
}

///|
fn hex_of(value : Int32) -> Int32 raise ThriftError {
  if value >= 0x30 && value <= 0x39 {
    value - 0x30
  } else if value >= 0x61 && value <= 0x66 {
    value - 0x61 + 10
  } else if value >= 0x41 && value <= 0x46 {
    value - 0x41 + 10
  } else {
    raise Malformed("not a hexadecimal digit")
  }
}

///|
/// The comma between two entries of a container's own header, which is read before its element
/// context opens and so has no context to put the comma in.
fn Json::comma(self : Json) -> Unit raise ThriftError {
  self.skip_space()
  if self.off >= self.data.length() {
    raise Truncated
  }
  if self.data[self.off] != b',' {
    raise Malformed("expected a comma at " + self.off.to_string())
  }
  self.off = self.off + 1
}

///|
/// `["type",size,` — the type name and the count are read before the element context opens, so
/// that only the elements themselves count towards the container's own end.
fn Json::begin_counted(self : Json) -> (Int32, Int32) raise ThriftError {
  self.read_pre()
  self.expect(b'[')
  let type_ = type_of_name(self.token_text())
  self.comma()
  let size = self.token_int().to_int()
  if size > 0 {
    // The comma between the count and the first element is part of the header: the element
    // context opens after it, so nothing would put it there.
    self.comma()
  }
  (type_, size)
}

///|
pub impl Protocol for Json with fn read_list_begin(self) {
  let (type_, size) = self.begin_counted()
  if size == 0 {
    self.expect(b']')
    self.read_post()
  } else {
    self.parse.push(ListFirst)
    self.parse_closers.push({
      depth: self.parse.length() - 1,
      tally: Items,
      remaining: size,
    })
  }
  (type_, size)
}

///|
pub impl Protocol for Json with fn read_set_begin(self) {
  self.read_list_begin()
}

///|
pub impl Protocol for Json with fn read_map_begin(self) {
  self.read_pre()
  self.expect(b'[')
  let key = type_of_name(self.token_text())
  self.comma()
  let value = type_of_name(self.token_text())
  self.comma()
  let size = self.token_int().to_int()
  self.comma()
  self.expect(b'{')
  if size == 0 {
    self.expect(b'}')
    self.expect(b']')
    self.read_post()
  } else {
    // The map's own `[`, then the object its entries live in: the two contexts the close has to
    // unwind, in the order they were entered.
    self.parse.push(ListFirst)
    self.parse.push(ObjFirst)
    self.parse_closers.push({
      depth: self.parse.length() - 1,
      tally: Entries,
      // One per entry: a key and its value arrive as a pair, and only the value counts.
      remaining: size,
    })
  }
  (key, value, size)
}

///|
pub extend Json with Protocol::{
  reset,
  output,
  read_bytes,
  write_bytes,
  read_message_begin,
  read_message_end,
  write_message_begin,
  write_message_end,
  consumed,
  read_struct_begin,
  read_struct_end,
  write_struct_begin,
  write_struct_end,
  read_field_begin,
  write_field_begin,
  write_field_stop,
  read_bool,
  read_byte,
  read_i16,
  read_i32,
  read_i64,
  read_double,
  read_string,
  read_uuid,
  read_list_begin,
  read_set_begin,
  read_map_begin,
  write_bool,
  write_byte,
  write_i16,
  write_i32,
  write_i64,
  write_double,
  write_string,
  write_uuid,
  write_list_begin,
  write_set_begin,
  write_map_begin,
}
