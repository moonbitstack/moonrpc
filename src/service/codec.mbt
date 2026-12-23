///|
/// Open encoding contract for gRPC / Connect payloads (`application/grpc+<subtype>`).
///
/// Built-in `ProtoCodec` (`proto`) and `JsonCodec` (`json`) are pre-registered on
/// `CodecRegistry::new()`; callers can register custom codecs (e.g. MsgPack, CBOR)
/// without modifying `moonrpc`.
pub(open) trait Codec {
  fn name(Self) -> String
  fn content_subtype(Self) -> String
  fn encode(Self, &@mpreflect.Message) -> Bytes raise
  fn decode(Self, BytesView, &@mpreflect.Message) -> Unit raise
}

///|
/// Default protobuf binary codec (`application/grpc+proto`).
pub(all) struct ProtoCodec {}

///|
pub let proto_codec : ProtoCodec = ProtoCodec::{ }

///|
pub impl Codec for ProtoCodec with fn name(_self) {
  "proto"
}

///|
pub impl Codec for ProtoCodec with fn content_subtype(_self) {
  "proto"
}

///|
pub impl Codec for ProtoCodec with fn encode(_self, msg) {
  @mpproto.encode(msg)
}

///|
pub impl Codec for ProtoCodec with fn decode(_self, payload, msg) {
  @mpproto.decode(payload, msg)
}

///|
/// Protobuf canonical JSON codec (`application/grpc+json`).
pub(all) struct JsonCodec {}

///|
pub let json_codec : JsonCodec = JsonCodec::{ }

///|
pub impl Codec for JsonCodec with fn name(_self) {
  "json"
}

///|
pub impl Codec for JsonCodec with fn content_subtype(_self) {
  "json"
}

///|
pub impl Codec for JsonCodec with fn encode(_self, msg) {
  @utf8.encode(@mpjson.encode(msg))
}

///|
pub impl Codec for JsonCodec with fn decode(_self, payload, msg) {
  let text = @utf8.decode(payload)
  @mpjson.decode(text[:], msg)
}

///|
/// Mutable registry of wire codecs keyed by codec name and content-subtype.
pub struct CodecRegistry {
  codecs : Map[String, &Codec]
}

///|
/// Create a registry pre-populated with built-in `proto` and `json` codecs.
pub fn CodecRegistry::new() -> CodecRegistry {
  let reg : CodecRegistry = { codecs: Map([]), }
  reg.register(proto_codec)
  reg.register(json_codec)
  reg
}

///|
/// Register or replace a codec by its `name()` and `content_subtype()`.
pub fn CodecRegistry::register(self : CodecRegistry, codec : &Codec) -> Unit {
  self.codecs[codec.name().to_lower()] = codec
  self.codecs[codec.content_subtype().to_lower()] = codec
}

///|
/// Look up a codec by name or `application/grpc+<subtype>` /
/// `application/connect+<subtype>` content-type.
pub fn CodecRegistry::lookup(
  self : CodecRegistry,
  name_or_content_type : String,
) -> &Codec? {
  let lower = name_or_content_type.to_lower()
  match self.codecs.get(lower) {
    Some(c) => Some(c)
    None =>
      if lower.strip_prefix("application/grpc+") is Some(sub) {
        self.codecs.get(sub.to_owned())
      } else if lower.strip_prefix("application/connect+") is Some(sub) {
        self.codecs.get(sub.to_owned())
      } else {
        None
      }
  }
}

///|
/// Return all registered codec keys.
pub fn CodecRegistry::names(self : CodecRegistry) -> Array[String] {
  let out : Array[String] = []
  for k, _ in self.codecs {
    out.push(k)
  }
  out
}
