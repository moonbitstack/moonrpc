///|
pub impl Protocol for Json with fn write_i64(self, value) {
  self.value_i64(value)
}

///|
pub impl Protocol for Json with fn write_double(self, value) {
  self.pre()
  // A JSON number has no spelling for the three values IEEE 754 has and it does not, so the
  // protocol quotes them, as the reference implementation does.
  if value.is_nan() {
    self.quoted("NaN")
  } else if value == @double.infinity {
    self.quoted("Infinity")
  } else if value == @double.neg_infinity {
    self.quoted("-Infinity")
  } else {
    self.out.write_string_utf8(value.to_string())
  }
  self.post()
}

///|
pub impl Protocol for Json with fn write_string(self, value) {
  self.pre()
  self.quoted(value)
  self.post()
}

///|
pub impl Protocol for Json with fn write_bytes(self, body) {
  self.pre()
  self.quoted(@base64.encode(body[:]))
  self.post()
}

///|
/// A uuid as the sixteen bytes it is, written as the canonical `8-4-4-4-12` text: the
/// reference implementation writes that form rather than base64.
pub impl Protocol for Json with fn write_uuid(self, body) {
  if body.length() != 16 {
    abort("a uuid is sixteen bytes")
  }
  self.pre()
  self.quoted(uuid_text(body))
  self.post()
}

///|
fn uuid_text(body : Bytes) -> String {
  let out = StringBuilder()
  for i in 0..<16 {
    if i == 4 || i == 6 || i == 8 || i == 10 {
      out.write_char('-')
    }
    let byte = body[i].to_int()
    out.write_char(hex_char((byte >> 4) & 0xF))
    out.write_char(hex_char(byte & 0xF))
  }
  out.to_string()
}

///|
/// One hexadecimal digit as a character.
fn hex_char(value : Int32) -> Char {
  if value < 10 {
    Int32::unsafe_to_char(0x30 + value)
  } else {
    Int32::unsafe_to_char(0x61 + value - 10)
  }
}

///|
pub impl Protocol for Json with fn write_list_begin(self, elem, size) {
  self.pre()
  self.out.write_byte(b'[')
  self.dump.push(ListFirst)
  self.pre()
  self.quoted(type_name(elem))
  self.post()
  self.value_i64(size.to_int64())
  if size > 0 {
    self.dump_closers.push({
      depth: self.dump.length() - 1,
      tally: Items,
      remaining: size,
    })
  } else {
    self.out.write_byte(b']')
    ignore(self.dump.pop())
    self.post()
  }
}

///|
pub impl Protocol for Json with fn write_set_begin(self, elem, size) {
  self.write_list_begin(elem, size)
}

///|
/// A map is a list of two type names and a size, and then an object holding the entries.
pub impl Protocol for Json with fn write_map_begin(self, key, value, size) {
  self.pre()
  self.out.write_byte(b'[')
  self.dump.push(ListFirst)
  self.pre()
  self.quoted(type_name(key))
  self.post()
  self.pre()
  self.quoted(type_name(value))
  self.post()
  self.value_i64(size.to_int64())
  self.begin_object()
  if size > 0 {
    self.dump_closers.push({
      depth: self.dump.length() - 1,
      tally: Entries,
      // One per entry: a key and its value arrive as a pair, and only the value counts.
      remaining: size,
    })
  } else {
    // An empty map still carries its entry object: `["str","i32",0,{}]`.
    self.end_object()
    self.out.write_byte(b']')
    ignore(self.dump.pop())
    self.post()
  }
}

// -- reading ----------------------------------------------------------------

///|
/// Step over the whitespace between values.
fn Json::skip_space(self : Json) -> Unit {
  while self.off < self.data.length() {
    let byte = self.data[self.off]
    if byte == b' ' || byte == b'\t' || byte == b'\n' || byte == b'\r' {
      self.off = self.off + 1
    } else {
      break
    }
  }
}

///|
fn Json::peek(self : Json) -> Byte? {
  self.skip_space()
  if self.off < self.data.length() {
    Some(self.data[self.off])
  } else {
    None
  }
}

///|
fn Json::expect(self : Json, byte : Byte) -> Unit raise ThriftError {
  self.skip_space()
  if self.off >= self.data.length() {
    raise Truncated
  }
  if self.data[self.off] != byte {
    raise Malformed(
      "expected " + byte.to_int().to_string() + " at " + self.off.to_string(),
    )
  }
  self.off = self.off + 1
}

///|
/// The punctuation before a value of the innermost container.
fn Json::read_pre(self : Json) -> Unit raise ThriftError {
  self.skip_space()
  match self.parse[self.parse.length() - 1] {
    List | ObjKey =>
      match self.peek() {
        Some(b']') | Some(b'}') => ()
        Some(b',') => {
          self.off = self.off + 1
          self.skip_space()
        }
        Some(_) =>
          raise Malformed("expected a separator at " + self.off.to_string())
        None => raise Truncated
      }
    ObjValue => self.expect(b':')
    _ => ()
  }
}

///|
fn Json::read_post(self : Json) -> Unit raise ThriftError {
  advance(self.parse)
  self.read_close_finished()
}

///|
/// Count the value that just came in against the container it belongs to, and consume the end
/// of every container whose last value that was.
fn Json::read_close_finished(self : Json) -> Unit raise ThriftError {
  for ;; {
    let closer = match self.parse_closers.last() {
      None => break
      Some(c) => c
    }
    if closer.depth != self.parse.length() - 1 {
      break
    }
    let arrived = match closer.tally {
      Items => self.parse[self.parse.length() - 1] is List
      Entries => self.parse[self.parse.length() - 1] is ObjKey
    }
    if !arrived {
      break
    }
    closer.remaining = closer.remaining - 1
    if closer.remaining > 0 {
      break
    }
    ignore(self.parse_closers.pop())
    match closer.tally {
      Items => {
        self.expect(b']')
        ignore(self.parse.pop())
      }
      Entries => {
        self.expect(b'}')
        ignore(self.parse.pop())
        self.expect(b']')
        ignore(self.parse.pop())
      }
    }
    advance(self.parse)
  }
}

///|
fn Json::begin_read_object(self : Json) -> Unit raise ThriftError {
  self.read_pre()
  self.expect(b'{')
  self.parse.push(ObjFirst)
}

///|
fn Json::end_read_object(self : Json) -> Unit raise ThriftError {
  self.expect(b'}')
  ignore(self.parse.pop())
  self.read_post()
}

///|
/// The closing `}` of the field object a value was read out of, when the reader is back at the
/// depth that object was opened at.
fn Json::close_read_field(self : Json) -> Unit raise ThriftError {
  match self.read_fields.last() {
    Some(depth) if depth == self.parse.length() => {
      ignore(self.read_fields.pop())
      self.end_read_object()
    }
    _ => ()
  }
}

///|
/// A string as a value: the punctuation before it, its contents, and the step past it.
fn Json::read_text(self : Json) -> String raise ThriftError {
  self.read_pre()
  let text = self.token_text()
  self.read_post()
  text
}

///|
/// A string's contents, from the `"` at the cursor to its matching `"`, with no punctuation
/// before it and no step past it — the form the type names in a container's header take.
fn Json::token_text(self : Json) -> String raise ThriftError {
  self.skip_space()
  if self.off >= self.data.length() {
    raise Truncated
  }
  if self.data[self.off] != b'"' {
    // `null` is what an absent string reads as in the reference implementation.
    if self.data[self.off] == b'n' {
      if self.off + 4 > self.data.length() {
        raise Truncated
      }
      self.off = self.off + 4
      return ""
    }
    raise Malformed("expected a string at " + self.off.to_string())
  }
  self.off = self.off + 1
  let out = @buffer.Buffer()
  for ;; {
    if self.off >= self.data.length() {
      raise Truncated
    }
    let byte = self.data[self.off]
    self.off = self.off + 1
    if byte == b'"' {
      break
    }
    if byte != b'\\' {
      out.write_byte(byte)
      continue
    }
    if self.off >= self.data.length() {
      raise Truncated
    }
    let escape = self.data[self.off]
    self.off = self.off + 1
    match escape {
      b'"' => out.write_byte(b'"')
      b'\\' => out.write_byte(b'\\')
      b'/' => out.write_byte(b'/')
      b'b' => out.write_byte(8)
      b'f' => out.write_byte(12)
      b'n' => out.write_byte(b'\n')
      b'r' => out.write_byte(b'\r')
      b't' => out.write_byte(b'\t')
      b'u' => {
        let mut value = 0
        for _ in 0..<4 {
          if self.off >= self.data.length() {
            raise Truncated
          }
          let digit = hex_digit(self.data[self.off])
          self.off = self.off + 1
          value = (value << 4) | digit
        }
        // A character outside the basic plane arrives as a surrogate pair: two escapes.
        if value >= 0xD800 && value <= 0xDBFF {
          if self.off + 6 <= self.data.length() &&
            self.data[self.off] == b'\\' &&
            self.data[self.off + 1] == b'u' {
            self.off = self.off + 2
            let mut low = 0
            for _ in 0..<4 {
              low = (low << 4) | hex_digit(self.data[self.off])
              self.off = self.off + 1
            }
            if low >= 0xDC00 && low <= 0xDFFF {
              let code = 0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00)
              out.write_bytesview(
                @utf8.encode(Int32::unsafe_to_char(code).to_string()),
              )
            }
          }
        } else {
          out.write_bytesview(
            @utf8.encode(Int32::unsafe_to_char(value).to_string()),
          )
        }
      }
      other =>
        raise Malformed(
          "this protocol does not define the escape " +
          other.to_int().to_string(),
        )
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn hex_digit(byte : Byte) -> Int32 raise ThriftError {
  let value = byte.to_int()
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
