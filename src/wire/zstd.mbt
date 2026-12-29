// Open compressor registry and Zstd streaming decompression with bomb guard.

///|
/// An open message compressor/decompressor that callers can register under a
/// custom `grpc-encoding` / `Connect-Content-Encoding` name.
pub(open) trait Compressor {
  fn name(Self) -> String
  fn compress(Self, BytesView) -> Bytes
  fn decompress(Self, BytesView, limit~ : Int32) -> Bytes?
}

///|
/// Identity (no-op) compressor.
pub struct IdentityCompressor {}

///|
pub impl Compressor for IdentityCompressor with fn name(_self) {
  "identity"
}

///|
pub impl Compressor for IdentityCompressor with fn compress(_self, body) {
  body.to_owned()
}

///|
pub impl Compressor for IdentityCompressor with fn decompress(
  _self,
  body,
  limit~,
) {
  if body.length() > limit {
    None
  } else {
    Some(body.to_owned())
  }
}

///|
/// Gzip (RFC 1952) compressor.
pub struct GzipCompressor {}

///|
pub impl Compressor for GzipCompressor with fn name(_self) {
  "gzip"
}

///|
pub impl Compressor for GzipCompressor with fn compress(_self, body) {
  @gzip.gzip(body)
}

///|
pub impl Compressor for GzipCompressor with fn decompress(_self, body, limit~) {
  if body.length() > limit {
    return None
  }
  Some(@gzip.gunzip(body, limit~)) catch {
    _ => None
  }
}

///|
/// Raw DEFLATE (RFC 1951) compressor.
pub struct DeflateCompressor {}

///|
pub impl Compressor for DeflateCompressor with fn name(_self) {
  "deflate"
}

///|
pub impl Compressor for DeflateCompressor with fn compress(_self, body) {
  @deflate.deflate(body)
}

///|
pub impl Compressor for DeflateCompressor with fn decompress(
  _self,
  body,
  limit~,
) {
  if body.length() > limit {
    return None
  }
  Some(@deflate.inflate(body, limit~)) catch {
    _ => None
  }
}

///|
/// Zstd compressor backed by `@moonzip/zstd`.
pub struct ZstdCompressor {
  level : Int32
}

///|
pub fn ZstdCompressor::new(level~ : Int32 = 3) -> ZstdCompressor {
  { level, }
}

///|
pub impl Compressor for ZstdCompressor with fn name(_self) {
  "zstd"
}

///|
pub impl Compressor for ZstdCompressor with fn compress(self, body) {
  @zstd.zstd(body, level=self.level)
}

///|
pub impl Compressor for ZstdCompressor with fn decompress(_self, body, limit~) {
  decode_zstd_guarded(body, limit~)
}

///|
/// Stream-decompress a Zstd payload while tracking cumulative output bytes
/// against `limit` so compression bombs abort immediately.
pub fn decode_zstd_guarded(
  body : BytesView,
  limit~ : Int32 = max_message_size,
) -> Bytes? {
  if limit < 0 || body.length() > limit {
    return None
  }
  let reader = @zstd.Reader::new(limit~)
  let out = Array(capacity=4)
  let mut total = 0
  let chunk_size = 4096
  let mut offset = 0
  try {
    while offset < body.length() {
      let end = if offset + chunk_size < body.length() {
        offset + chunk_size
      } else {
        body.length()
      }
      let piece = reader.push(body[offset:end])
      total = total + piece.length()
      if total > limit {
        return None
      }
      out.push(piece)
      offset = end
    }
    let tail = reader.finish()
    total = total + tail.length()
    if total > limit {
      return None
    }
    out.push(tail)
  } catch {
    _ => return None
  }
  let buf = Buffer(capacity=total)
  for part in out {
    buf.write_bytesview(part)
  }
  Some(buf.to_bytes())
}

///|
/// Registry mapping encoding names to open `Compressor` implementations.
pub struct CompressorRegistry {
  items : Map[String, &Compressor]
}

///|
/// Empty registry.
pub fn CompressorRegistry::new() -> CompressorRegistry {
  { items: {}, }
}

///|
/// Default registry containing `identity`, `gzip`, `deflate`, and `zstd`.
pub fn CompressorRegistry::defaults() -> CompressorRegistry {
  let reg = CompressorRegistry::new()
  reg.register(IdentityCompressor::{ })
  reg.register(GzipCompressor::{ })
  reg.register(DeflateCompressor::{ })
  reg.register(ZstdCompressor::new())
  reg
}

///|
/// Register or replace a compressor by its lowercase `name()`.
pub fn CompressorRegistry::register(
  self : CompressorRegistry,
  compressor : &Compressor,
) -> Unit {
  self.items[compressor.name().to_lower()] = compressor
}

///|
/// Look up a compressor by encoding name (case-insensitive).
pub fn CompressorRegistry::get(
  self : CompressorRegistry,
  name : String,
) -> &Compressor? {
  self.items.get(name.to_lower())
}

///|
/// All registered encoding names.
pub fn CompressorRegistry::names(self : CompressorRegistry) -> Array[String] {
  let out : Array[String] = []
  for k, _ in self.items {
    out.push(k)
  }
  out
}

///|
/// Comma-separated accept-encoding header value for all registered compressors.
pub fn CompressorRegistry::accept_header(self : CompressorRegistry) -> String {
  self.names().join(",")
}

///|
/// Compress a payload with the named compressor, returning `None` if unknown.
pub fn CompressorRegistry::compress(
  self : CompressorRegistry,
  name : String,
  body : BytesView,
) -> Bytes? {
  match self.get(name) {
    Some(c) => Some(c.compress(body))
    None => None
  }
}

///|
/// Decompress a payload with the named compressor and `limit` bomb guard.
pub fn CompressorRegistry::decompress(
  self : CompressorRegistry,
  name : String,
  body : BytesView,
  limit~ : Int32 = max_message_size,
) -> Bytes? {
  match self.get(name) {
    Some(c) => c.decompress(body, limit~)
    None => None
  }
}
