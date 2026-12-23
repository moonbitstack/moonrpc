// The protobuf binary wire runtime (`moonbitstack/moonproto/wire`) every gRPC
// message serialises through: varints, zigzag-coded signed ints, `fixed32` /
// `fixed64`, length-delimited fields, packed repeated fields, and
// `map<string,string>` entries. This writes one message touching every scalar
// kind, prints the tag stream, and reads each field straight back.
//
//     moon run src/examples/05-protobuf-wire

///|
fn join_ints(xs : Array[Int32]) -> String {
  let buf = StringBuilder()
  for i, x in xs {
    if i > 0 {
      buf.write_string(", ")
    }
    buf.write_string(x.to_string())
  }
  buf.to_string()
}

///|
fn run() -> Unit raise {
  let buf = @buffer.Buffer()
  @wire.append_tag(buf, 1, LengthDelimited)
  @wire.append_string(buf, "heke1228"[:])
  @wire.append_tag(buf, 2, Varint)
  @wire.append_varint(buf, (-1 : Int32).to_int64().reinterpret_as_uint64())
  @wire.append_tag(buf, 3, Varint)
  @wire.append_varint(buf, @wire.encode_zigzag(-233L))
  @wire.append_tag(buf, 4, Varint)
  @wire.append_varint(buf, 23333UL)
  @wire.append_tag(buf, 5, Varint)
  @wire.append_varint(buf, @wire.encode_bool(true))
  @wire.append_tag(buf, 6, Varint)
  @wire.append_varint(buf, 2UL)
  @wire.append_tag(buf, 7, Fixed32)
  @wire.append_fixed32(buf, 66666U)
  @wire.append_tag(buf, 8, Fixed64)
  @wire.append_fixed64(buf, 23333UL)
  @wire.append_tag(buf, 9, LengthDelimited)
  @wire.append_bytes(buf, b"qwq"[:])
  let packed = @buffer.Buffer()
  for n in [23, 42, 233] {
    @wire.append_varint(packed, n.to_int64().reinterpret_as_uint64())
  }
  @wire.append_tag(buf, 10, LengthDelimited)
  @wire.append_bytes(buf, packed.to_bytes()[:])
  let entry = @buffer.Buffer()
  @wire.append_tag(entry, 1, LengthDelimited)
  @wire.append_string(entry, "emm"[:])
  @wire.append_tag(entry, 2, LengthDelimited)
  @wire.append_string(entry, "hhh"[:])
  @wire.append_tag(buf, 11, LengthDelimited)
  @wire.append_bytes(buf, entry.to_bytes()[:])
  let body = buf.to_bytes()
  println("\{body.length()} octets: \{@base16.encode(body)}")

  let view = body[:]
  let end = body.length()
  let mut pos = 0
  while pos < end {
    let (field, wire, next) = @wire.consume_tag(view, at=pos, limit=end)
    pos = next
    let shown = match field {
      1 => {
        let (s, p) = @wire.consume_string(view, at=pos, limit=end)
        pos = p
        s
      }
      2 => {
        let (v, p) = @wire.consume_varint(view, at=pos, limit=end)
        pos = p
        v.reinterpret_as_int64().to_int().to_string()
      }
      3 => {
        let (v, p) = @wire.consume_varint(view, at=pos, limit=end)
        pos = p
        @wire.decode_zigzag(v).to_string()
      }
      4 => {
        let (v, p) = @wire.consume_varint(view, at=pos, limit=end)
        pos = p
        v.to_string()
      }
      5 => {
        let (v, p) = @wire.consume_varint(view, at=pos, limit=end)
        pos = p
        @wire.decode_bool(v).to_string()
      }
      6 => {
        let (v, p) = @wire.consume_varint(view, at=pos, limit=end)
        pos = p
        v.reinterpret_as_int64().to_int().to_string()
      }
      7 => {
        let (v, p) = @wire.consume_fixed32(view, at=pos, limit=end)
        pos = p
        v.to_string()
      }
      8 => {
        let (v, p) = @wire.consume_fixed64(view, at=pos, limit=end)
        pos = p
        v.to_string()
      }
      9 => {
        let (b, p) = @wire.consume_bytes(view, at=pos, limit=end)
        pos = p
        "\{b.length()} bytes"
      }
      10 => {
        let (raw, p) = @wire.consume_bytes(view, at=pos, limit=end)
        pos = p
        let xs : Array[Int32] = []
        let mut q = 0
        while q < raw.length() {
          let (v, nq) = @wire.consume_varint(raw, at=q, limit=raw.length())
          xs.push(v.reinterpret_as_int64().to_int())
          q = nq
        }
        "[" + join_ints(xs) + "]"
      }
      11 => {
        let (raw, p) = @wire.consume_bytes(view, at=pos, limit=end)
        pos = p
        let mut k = ""
        let mut v = ""
        let mut q = 0
        while q < raw.length() {
          let (ef, ew, nq) = @wire.consume_tag(raw, at=q, limit=raw.length())
          q = nq
          match (ef, ew) {
            (1, LengthDelimited) => {
              let (s, nnq) = @wire.consume_string(raw, at=q, limit=raw.length())
              k = s
              q = nnq
            }
            (2, LengthDelimited) => {
              let (s, nnq) = @wire.consume_string(raw, at=q, limit=raw.length())
              v = s
              q = nnq
            }
            _ => q = @wire.skip_field(raw, at=q, limit=raw.length())
          }
        }
        "\{k} => \{v}"
      }
      _ => {
        pos = @wire.skip_field(view, at=pos, limit=end)
        "(skipped)"
      }
    }
    println("  field \{field} (\{wire.code()}) = \{shown}")
  }
}

///|
#coverage.skip
fn main {
  run() catch {
    e => println("error: \{e}")
  }
}
