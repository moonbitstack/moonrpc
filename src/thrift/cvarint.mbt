///|
pub impl Protocol for Compact with fn read_double(self) {
  let mut bits = 0L
  for i in 0..<8 {
    bits = bits | (self.read_raw_byte().to_int64() << (8 * i))
  }
  bits.reinterpret_as_double()
}

///|
pub impl Protocol for Compact with fn write_string(self, value) {
  let body = @utf8.encode(value)
  self.write_varint(body.length().to_int64())
  self.out.write_bytesview(body)
}

///|
pub impl Protocol for Compact with fn read_string(self) {
  let n = self.read_varint().to_int()
  if n < 0 {
    raise Truncated
  }
  self.need(n)
  let body = self.data[self.off:self.off + n].to_owned()
  self.off = self.off + n
  @utf8.decode_lossy(body[:])
}

///|
pub impl Protocol for Compact with fn write_bytes(self, body) {
  self.write_varint(body.length().to_int64())
  self.out.write_bytesview(body)
}

///|
pub impl Protocol for Compact with fn read_bytes(self) {
  let n = self.read_varint().to_int()
  if n < 0 {
    raise Truncated
  }
  self.need(n)
  let body = self.data[self.off:self.off + n].to_owned()
  self.off = self.off + n
  body
}

// Sixteen bytes with no varint in front, where a binary value would carry one.

///|
pub impl Protocol for Compact with fn write_uuid(self, body) {
  if body.length() != 16 {
    abort("a uuid is sixteen bytes")
  }
  self.out.write_bytesview(body)
}

///|
pub impl Protocol for Compact with fn read_uuid(self) {
  self.need(16)
  let body = self.data[self.off:self.off + 16].to_owned()
  self.off = self.off + 16
  body
}

///|
pub impl Protocol for Compact with fn write_field_begin(self, type_, id) {
  if type_ == type_bool {
    self.pending_field = true
    self.pending_id = id
  } else {
    self.write_field_header(compact_of(type_), id)
  }
}

///|
pub impl Protocol for Compact with fn read_field_begin(self) {
  let header = self.read_raw_byte()
  if (header & 0x0F) == type_stop {
    return (type_stop, 0)
  }
  let modifier = (header >> 4) & 0x0F
  let id = if modifier == 0 {
    unzigzag(self.read_varint())
  } else {
    self.last_field + modifier
  }
  let compact_type = header & 0x0F
  if compact_type == compact_true || compact_type == compact_false {
    self.bool_ready = true
    self.bool_value = compact_type == compact_true
  }
  self.last_field = id
  (type_of(compact_type), id)
}

///|
pub impl Protocol for Compact with fn write_field_stop(self) {
  self.write_byte(type_stop)
}

///|
pub impl Protocol for Compact with fn write_message_begin(
  self,
  name,
  kind,
  seqid,
) {
  self.write_byte(compact_protocol_id)
  self.write_byte((compact_version & 0x1F) | ((kind << 5) & 0xE0))
  self.write_varint(seqid.to_int64() & 0xFFFFFFFFL)
  self.write_string(name)
}

///|
pub impl Protocol for Compact with fn read_message_begin(self) {
  let id = self.read_raw_byte()
  if id != compact_protocol_id {
    raise BadVersion(id)
  }
  let version_and_kind = self.read_raw_byte()
  let version = version_and_kind & 0x1F
  if version != compact_version {
    raise BadVersion(version_and_kind)
  }
  let kind = (version_and_kind >> 5) & 0x07
  let seqid = to_i32(self.read_varint())
  let name = self.read_string()
  (name, kind, seqid)
}

// A list and a set are the same bytes here: one header with the element type in the low
// four bits and the size in the high four, fifteen meaning a varint follows. Which of the
// two a field is says so in the field header; a nested collection does not tell, and
// Apache Thrift's readers do not ask.

///|
fn Compact::write_collection_begin(
  self : Compact,
  elem : Int32,
  size : Int32,
) -> Unit {
  let compact_type = compact_of(elem)
  if size <= 14 {
    self.write_byte((size << 4) | compact_type)
  } else {
    self.write_byte(0xF0 | compact_type)
    self.write_varint(size.to_int64() & 0xFFFFFFFFL)
  }
}

///|
fn Compact::read_collection_begin(
  self : Compact,
) -> (Int32, Int32) raise ThriftError {
  let header = self.read_raw_byte()
  let mut size = (header >> 4) & 0x0F
  if size == 15 {
    size = self.read_varint().to_int()
  }
  (type_of(header & 0x0F), size)
}

///|
/// A binary message has no closing marker: the last field's stop is the end.
pub impl Protocol for Compact with fn read_message_end(self) {
  ignore(self)
}

///|
pub impl Protocol for Compact with fn write_message_end(self) {
  ignore(self)
}

///|
pub impl Protocol for Compact with fn consumed(self) {
  self.off
}

///|
pub impl Protocol for Compact with fn write_list_begin(self, elem, size) {
  self.write_collection_begin(elem, size)
}

///|
pub impl Protocol for Compact with fn write_set_begin(self, elem, size) {
  self.write_collection_begin(elem, size)
}

///|
pub impl Protocol for Compact with fn read_set_begin(self) {
  self.read_collection_begin()
}

///|
pub impl Protocol for Compact with fn read_list_begin(self) {
  self.read_collection_begin()
}

///|
pub impl Protocol for Compact with fn write_map_begin(self, key, value, size) {
  if size == 0 {
    self.write_byte(0)
    return
  }
  self.write_varint(size.to_int64() & 0xFFFFFFFFL)
  self.write_byte((compact_of(key) << 4) | compact_of(value))
}

///|
pub impl Protocol for Compact with fn read_map_begin(self) {
  let size = self.read_varint().to_int()
  if size == 0 {
    return (type_stop, type_stop, 0)
  }
  let header = self.read_raw_byte()
  (type_of((header >> 4) & 0x0F), type_of(header & 0x0F), size)
}

// A struct's fields restart the delta at zero, and the enclosing struct's last field
// id is restored afterwards.

///|
pub impl Protocol for Compact with fn read_struct_begin(self) {
  self.field_stack.push(self.last_field)
  self.last_field = 0
}

///|
pub impl Protocol for Compact with fn read_struct_end(self) {
  self.last_field = self.field_stack.pop().unwrap_or(0)
}

///|
pub impl Protocol for Compact with fn write_struct_begin(self, name) {
  ignore(name)
  self.field_stack.push(self.last_field)
  self.last_field = 0
}

///|
pub impl Protocol for Compact with fn write_struct_end(self) {
  self.last_field = self.field_stack.pop().unwrap_or(0)
}

///|
pub extend Compact with Protocol::{
  reset,
  output,
  read_bytes,
  write_bytes,
  read_message_begin,
  write_message_begin,
  read_message_end,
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
