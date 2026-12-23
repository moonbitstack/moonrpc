// Thin typed wrapper over `moonbitstack/moonproto/wire`.

///|
#derive(Eq)
pub(all) enum WireType {
  Varint
  Fixed64
  LengthDelim
  Fixed32
}

///|
pub fn WireType::from(w : @mpwire.WireType) -> WireType raise @mpwire.Refused {
  match w {
    Varint => Varint
    Fixed64 => Fixed64
    LengthDelimited => LengthDelim
    Fixed32 => Fixed32
    _ => raise @mpwire.Refused::WireType(0, w.code())
  }
}

///|
pub struct Writer {
  buf : @buffer.Buffer
}

///|
pub fn Writer::new() -> Writer {
  { buf: @buffer.Buffer(), }
}

///|
pub fn Writer::to_bytes(self : Writer) -> Bytes {
  self.buf.to_bytes()
}

///|
pub fn Writer::uint32(self : Writer, field : Int32, value : UInt32) -> Unit {
  @mpwire.append_tag(self.buf, field, @mpwire.WireType::Varint)
  @mpwire.append_varint(self.buf, value.to_uint64())
}

///|
pub fn Writer::int32(self : Writer, field : Int32, value : Int32) -> Unit {
  @mpwire.append_tag(self.buf, field, @mpwire.WireType::Varint)
  @mpwire.append_varint(self.buf, value.to_int64().reinterpret_as_uint64())
}

///|
pub fn Writer::enum_(self : Writer, field : Int32, value : Int32) -> Unit {
  self.int32(field, value)
}

///|
pub fn Writer::int64(self : Writer, field : Int32, value : Int64) -> Unit {
  @mpwire.append_tag(self.buf, field, @mpwire.WireType::Varint)
  @mpwire.append_varint(self.buf, value.reinterpret_as_uint64())
}

///|
pub fn Writer::bool_(self : Writer, field : Int32, value : Bool) -> Unit {
  @mpwire.append_tag(self.buf, field, @mpwire.WireType::Varint)
  @mpwire.append_varint(self.buf, @mpwire.encode_bool(value))
}

///|
pub fn Writer::string_(self : Writer, field : Int32, value : String) -> Unit {
  @mpwire.append_tag(self.buf, field, @mpwire.WireType::LengthDelimited)
  @mpwire.append_string(self.buf, value[:])
}

///|
pub fn Writer::bytes_(self : Writer, field : Int32, value : Bytes) -> Unit {
  @mpwire.append_tag(self.buf, field, @mpwire.WireType::LengthDelimited)
  @mpwire.append_bytes(self.buf, value[:])
}

///|
pub fn Writer::message_(self : Writer, field : Int32, value : Bytes) -> Unit {
  self.bytes_(field, value)
}

///|
pub fn Writer::varint(self : Writer, value : UInt64) -> Unit {
  @mpwire.append_varint(self.buf, value)
}

///|
pub fn Writer::double_(self : Writer, field : Int32, value : Double) -> Unit {
  @mpwire.append_tag(self.buf, field, @mpwire.WireType::Fixed64)
  @mpwire.append_fixed64(self.buf, value.reinterpret_as_uint64())
}

///|
pub struct Reader {
  data : Bytes
  mut pos : Int32
  end : Int32
}

///|
pub fn Reader::new(data : Bytes) -> Reader {
  { data, pos: 0, end: data.length(), }
}

///|
pub fn Reader::eof(self : Reader) -> Bool {
  self.pos >= self.end
}

///|
pub fn Reader::read_tag(
  self : Reader,
) -> (Int32, WireType) raise @mpwire.Refused {
  let (field, wire, next) = @mpwire.consume_tag(
    self.data[:],
    at=self.pos,
    limit=self.end,
  )
  self.pos = next
  (field, WireType::from(wire))
}

///|
pub fn Reader::read_varint(self : Reader) -> UInt64 raise @mpwire.Refused {
  let (v, next) = @mpwire.consume_varint(
    self.data[:],
    at=self.pos,
    limit=self.end,
  )
  self.pos = next
  v
}

///|
pub fn Reader::read_uint32(self : Reader) -> UInt32 raise @mpwire.Refused {
  self.read_varint().to_uint()
}

///|
pub fn Reader::read_int32(self : Reader) -> Int32 raise @mpwire.Refused {
  self.read_varint().to_int()
}

///|
pub fn Reader::read_int64(self : Reader) -> Int64 raise @mpwire.Refused {
  self.read_varint().reinterpret_as_int64()
}

///|
pub fn Reader::read_bool(self : Reader) -> Bool raise @mpwire.Refused {
  @mpwire.decode_bool(self.read_varint())
}

///|
pub fn Reader::read_bytes(self : Reader) -> Bytes raise @mpwire.Refused {
  let (v, next) = @mpwire.consume_bytes(
    self.data[:],
    at=self.pos,
    limit=self.end,
  )
  self.pos = next
  v.to_owned()
}

///|
pub fn Reader::read_len_delim(self : Reader) -> Bytes raise @mpwire.Refused {
  self.read_bytes()
}

///|
pub fn Reader::read_string(self : Reader) -> String raise @mpwire.Refused {
  let (v, next) = @mpwire.consume_string(
    self.data[:],
    at=self.pos,
    limit=self.end,
  )
  self.pos = next
  v
}

///|
pub fn Reader::skip(
  self : Reader,
  _wire : WireType,
) -> Unit raise @mpwire.Refused {
  // Note: `consume_tag` already advanced `self.pos`, so we back up or pass tag;
  // callers call `read_skip(field, wire)` when skipping arbitrary fields, or
  // we re-use `skip_wire`.
  match _wire {
    Varint => ignore(self.read_varint())
    Fixed64 => {
      let (_, next) = @mpwire.consume_fixed64(
        self.data[:],
        at=self.pos,
        limit=self.end,
      )
      self.pos = next
    }
    LengthDelim => ignore(self.read_bytes())
    Fixed32 => {
      let (_, next) = @mpwire.consume_fixed32(
        self.data[:],
        at=self.pos,
        limit=self.end,
      )
      self.pos = next
    }
  }
}
