// gRPC-Web frame encoding and decoding:
//   - 0x00 / 0x01: data frame (uncompressed / compressed)
//   - 0x80: trailer frame carrying HTTP/1.1-style `key: value\r\n` pairs
//   - grpc-web-text: standard base64 wrapper around the binary frame stream

///|
/// Wire content-type variants of gRPC-Web.
#derive(Eq, Debug)
pub(all) enum WebFormat {
  Proto
  Json
  TextProto
  TextJson
}

///|
/// Detect the gRPC-Web format from a `content-type` header value.
pub fn WebFormat::of_content_type(ct : StringView) -> WebFormat? {
  let lower = ct.to_owned().to_lower()
  if lower.has_prefix("application/grpc-web-text+json") {
    Some(TextJson)
  } else if lower.has_prefix("application/grpc-web-text") {
    Some(TextProto)
  } else if lower.has_prefix("application/grpc-web+json") {
    Some(Json)
  } else if lower.has_prefix("application/grpc-web") {
    Some(Proto)
  } else {
    None
  }
}

///|
/// Whether this format uses base64 text framing on the wire.
pub fn WebFormat::is_text(self : WebFormat) -> Bool {
  match self {
    TextProto | TextJson => true
    Proto | Json => false
  }
}

///|
/// Whether this format carries JSON payloads instead of Protobuf bytes.
pub fn WebFormat::is_json(self : WebFormat) -> Bool {
  match self {
    Json | TextJson => true
    Proto | TextProto => false
  }
}

///|
/// Canonical `content-type` header value for this format.
pub fn WebFormat::content_type(self : WebFormat) -> String {
  match self {
    Proto => "application/grpc-web+proto"
    Json => "application/grpc-web+json"
    TextProto => "application/grpc-web-text+proto"
    TextJson => "application/grpc-web-text+json"
  }
}

///|
/// A single decoded gRPC-Web frame.
#derive(Eq, Debug)
pub(all) enum WebFrame {
  Data(compressed~ : Bool, payload~ : Bytes)
  Trailer(Array[(String, String)])
}

///|
/// Encode a gRPC-Web data frame (`0x00` or `0x01` + 4-byte BE length + payload).
pub fn encode_data_frame(payload : Bytes, compressed~ : Bool = false) -> Bytes {
  let buf = Buffer()
  buf.write_byte((if compressed { 0x01 } else { 0x00 }).to_byte())
  @fixed.write_u32(buf, payload.length().reinterpret_as_uint())
  buf.write_bytesview(payload)
  buf.to_bytes()
}

///|
/// Encode a gRPC-Web trailer frame (`0x80` + 4-byte BE length + `k: v\r\n`).
pub fn encode_trailer_frame(trailers : Array[(String, String)]) -> Bytes {
  let text = StringBuilder()
  for pair in trailers {
    text.write_string(pair.0.to_lower())
    text.write_string(": ")
    text.write_string(pair.1)
    text.write_string("\r\n")
  }
  let body = @utf8.encode(text.to_string())
  let buf = Buffer()
  buf.write_byte(b'\x80')
  @fixed.write_u32(buf, body.length().reinterpret_as_uint())
  buf.write_bytesview(body)
  buf.to_bytes()
}

///|
/// Decode all complete gRPC-Web frames from a binary buffer.
pub fn decode_frames(data : Bytes) -> Array[WebFrame] {
  let out : Array[WebFrame] = []
  let mut off = 0
  while data.length() - off >= 5 {
    let flag = data[off].to_int()
    guard @fixed.read_u32(data[:], at=off + 1) is Some(raw_len) else { break }
    let len = raw_len.reinterpret_as_int()
    if len < 0 || data.length() - off - 5 < len {
      break
    }
    let payload = data[off + 5:off + 5 + len].to_owned()
    if (flag & 0x80) != 0 {
      out.push(Trailer(parse_trailers(payload)))
    } else {
      out.push(Data(compressed=(flag & 0x01) != 0, payload~))
    }
    off = off + 5 + len
  }
  out
}

///|
fn parse_trailers(body : Bytes) -> Array[(String, String)] {
  let s = @utf8.decode_lossy(body[:])
  let out : Array[(String, String)] = []
  for raw_line in s.split("\n") {
    let line = raw_line.trim_end(chars="\r").to_owned()
    if line.length() == 0 {
      continue
    }
    match line.find(":") {
      Some(idx) => {
        let k = line[:idx].trim().to_owned().to_lower()
        let v = line[idx + 1:].trim().to_owned()
        out.push((k, v))
      }
      None => ()
    }
  }
  out
}

///|
/// Encode binary gRPC-Web frames for the requested wire format (base64 when text).
pub fn encode_body(raw : Bytes, format : WebFormat) -> Bytes {
  if format.is_text() {
    @utf8.encode(@base64.encode(raw[:]))
  } else {
    raw
  }
}

///|
/// Decode a gRPC-Web wire body into binary frame bytes (base64-decodes when text).
pub fn decode_body(body : Bytes, format : WebFormat) -> Bytes? {
  if format.is_text() {
    let s = @utf8.decode_lossy(body[:])
    let clean = StringBuilder()
    for ch in s {
      if ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n' {
        clean.write_char(ch)
      }
    }
    Some(@base64.decode(clean.to_string()[:])) catch {
      _ => None
    }
  } else {
    Some(body)
  }
}
