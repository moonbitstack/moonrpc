///|
pub impl Protocol for Header with fn reset(self, input) {
  self.broken = false
  if input.length() == 0 {
    self.use_compact = self.write_protocol == header_protocol_compact
    self.inner().reset(b"")
    return
  }
  let frame = decode_header_frame(input) catch {
    _ => {
      self.broken = true
      return
    }
  }
  self.frame_protocol = frame.protocol
  self.frame_headers = frame.headers
  self.use_compact = frame.protocol == header_protocol_compact
  // A server that read a compressed request answers the same way, so a caller that asked for
  // zlib keeps getting it without saying so on every call.
  if frame.transforms.length() > 0 && self.transforms.length() == 0 {
    self.transforms = []
    for t in frame.transforms {
      self.transforms.push(t)
    }
  }
  self.inner().reset(frame.payload)
}

///|
pub impl Protocol for Header with fn output(self) {
  encode_header_frame(
    self.inner().output(),
    // The id names the protocol the payload behind it is in, and `inner` picks that from
    // `use_compact` — set by this side's own choice before it writes, or, for a server, by the
    // frame it just read. Naming `write_protocol` here instead answered a compact caller with
    // compact bytes under a "binary" label.
    protocol=self.out_protocol(),
    seqid=self.seqid,
    transforms=self.transforms,
    headers=self.write_headers,
  ) catch {
    _ => b""
  }
}

///|
/// A read on a frame that would not decode reports the frame as truncated, which is what a
/// caller can act on: the bytes never arrived intact.
fn Header::check(self : Header) -> Unit raise ThriftError {
  if self.broken {
    raise Truncated
  }
}

///|
/// The same, for the two reads the trait declares without a raise: they do nothing on a
/// frame that would not decode, and the field read that follows is the one that reports it.
fn Header::check_quiet(self : Header) -> Bool {
  !self.broken
}

///|
pub impl Protocol for Header with fn read_message_begin(self) {
  self.check()
  self.inner().read_message_begin()
}

///|
pub impl Protocol for Header with fn write_message_begin(
  self,
  name,
  kind,
  seqid,
) {
  self.seqid = seqid
  self.inner().write_message_begin(name, kind, seqid)
}

///|
pub impl Protocol for Header with fn read_message_end(self) {
  self.inner().read_message_end()
}

///|
pub impl Protocol for Header with fn write_message_end(self) {
  self.inner().write_message_end()
}

///|
pub impl Protocol for Header with fn consumed(self) {
  self.inner().consumed()
}

///|
pub impl Protocol for Header with fn read_struct_begin(self) {
  if self.check_quiet() {
    self.inner().read_struct_begin()
  }
}

///|
pub impl Protocol for Header with fn read_struct_end(self) {
  if self.check_quiet() {
    self.inner().read_struct_end()
  }
}

///|
pub impl Protocol for Header with fn write_struct_begin(self, name) {
  self.inner().write_struct_begin(name)
}

///|
pub impl Protocol for Header with fn write_struct_end(self) {
  self.inner().write_struct_end()
}

///|
pub impl Protocol for Header with fn read_field_begin(self) {
  self.check()
  self.inner().read_field_begin()
}

///|
pub impl Protocol for Header with fn write_field_begin(self, type_, id) {
  self.inner().write_field_begin(type_, id)
}

///|
pub impl Protocol for Header with fn write_field_stop(self) {
  self.inner().write_field_stop()
}

///|
pub impl Protocol for Header with fn read_bool(self) {
  self.check()
  self.inner().read_bool()
}

///|
pub impl Protocol for Header with fn read_byte(self) {
  self.check()
  self.inner().read_byte()
}

///|
pub impl Protocol for Header with fn read_i16(self) {
  self.check()
  self.inner().read_i16()
}

///|
pub impl Protocol for Header with fn read_i32(self) {
  self.check()
  self.inner().read_i32()
}

///|
pub impl Protocol for Header with fn read_i64(self) {
  self.check()
  self.inner().read_i64()
}

///|
pub impl Protocol for Header with fn read_double(self) {
  self.check()
  self.inner().read_double()
}

///|
pub impl Protocol for Header with fn read_string(self) {
  self.check()
  self.inner().read_string()
}

///|
pub impl Protocol for Header with fn read_bytes(self) {
  self.check()
  self.inner().read_bytes()
}

///|
pub impl Protocol for Header with fn read_uuid(self) {
  self.check()
  self.inner().read_uuid()
}

///|
pub impl Protocol for Header with fn read_list_begin(self) {
  self.check()
  self.inner().read_list_begin()
}

///|
pub impl Protocol for Header with fn read_set_begin(self) {
  self.check()
  self.inner().read_set_begin()
}

///|
pub impl Protocol for Header with fn read_map_begin(self) {
  self.check()
  self.inner().read_map_begin()
}

///|
pub impl Protocol for Header with fn write_bool(self, value) {
  self.inner().write_bool(value)
}

///|
pub impl Protocol for Header with fn write_byte(self, value) {
  self.inner().write_byte(value)
}

///|
pub impl Protocol for Header with fn write_i16(self, value) {
  self.inner().write_i16(value)
}

///|
pub impl Protocol for Header with fn write_i32(self, value) {
  self.inner().write_i32(value)
}

///|
pub impl Protocol for Header with fn write_i64(self, value) {
  self.inner().write_i64(value)
}

///|
pub impl Protocol for Header with fn write_double(self, value) {
  self.inner().write_double(value)
}

///|
pub impl Protocol for Header with fn write_string(self, value) {
  self.inner().write_string(value)
}

///|
pub impl Protocol for Header with fn write_bytes(self, value) {
  self.inner().write_bytes(value)
}

///|
pub impl Protocol for Header with fn write_uuid(self, value) {
  self.inner().write_uuid(value)
}

///|
pub impl Protocol for Header with fn write_list_begin(self, elem, size) {
  self.inner().write_list_begin(elem, size)
}

///|
pub impl Protocol for Header with fn write_set_begin(self, elem, size) {
  self.inner().write_set_begin(elem, size)
}

///|
pub impl Protocol for Header with fn write_map_begin(self, key, value, size) {
  self.inner().write_map_begin(key, value, size)
}

///|
/// The promoted forms, so a caller holding a `Header` uses it the way it uses a `Binary`.
pub extend Header with Protocol::{
  reset,
  output,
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
  read_bytes,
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
  write_bytes,
  write_uuid,
  write_list_begin,
  write_set_begin,
  write_map_begin,
}
