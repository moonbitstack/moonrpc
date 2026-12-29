// The Connect client: the same four call kinds as the server, over a transport that does one
// HTTP POST and returns the reply whole. It is written against the protocol, not against a
// socket, so the same client speaks HTTP/1.1 and HTTP/2 and a test needs neither.

///|
/// One HTTP exchange as the client sees it: where to post, what type the body is, the body,
/// and the headers that go with it. A transport answers with the status, the headers and the
/// reply body.
pub(open) trait Transport {
  async fn post(Self, String, Content, Bytes, Array[@header.Header]) -> (
    Int32,
    Array[@header.Header],
    Bytes,
  )
}

///|
/// A call that failed: the protocol's status and message, the details it carried, and the
/// metadata the failure arrived with. A protocol error still has a head and, for a streaming
/// call, an end — and a caller that compares one needs what came with it, not only the code.
pub(all) struct Failure {
  status : @wire.Status
  message : String
  details : Array[Bytes]
  headers : Array[@header.Header]
  trailers : Array[@header.Header]
  // The messages that arrived before the call failed. A stream that answers twice and then
  // fails has answered twice, and a caller that compares the call needs both halves.
  payloads : Array[Bytes]
}

///|
pub(all) suberror CallFailed {
  CallFailed(Failure)
}

///|
/// A client over one transport.
pub struct Client[T] {
  transport : T
}

///|
pub fn[T] Client::new(transport : T) -> Client[T] {
  { transport, }
}

///|
/// A reply the caller reads: the messages in order, the headers the server sent, and any
/// trailing metadata from the end-stream envelope.
pub(all) struct Reply {
  messages : Array[Bytes]
  headers : Array[@header.Header]
  trailers : Array[@header.Header]
}

///|
/// The metadata headers a reply carried, which are the ones that are not the protocol's own.
fn reply_headers(headers : Array[@header.Header]) -> Array[@header.Header] {
  let out : Array[@header.Header] = []
  for h in headers {
    let name = @utf8.decode_lossy(h.name)
    if name == "content-type" ||
      name == "content-length" ||
      name == "connect-protocol-version" ||
      name == "connect-content-encoding" ||
      name.has_prefix(":") {
      continue
    }
    out.push(h)
  }
  out
}

///|
/// Whether a body is a run of envelopes: the first octet is the flag byte, and the four after
/// it are the length of the message they stand for. An end-stream-only reply — the shape a
/// failed client-streaming call takes — has a first envelope whose flag is 2, so the check
/// has to admit every combination of the compressed and end-stream bits.
fn looks_enveloped(body : Bytes) -> Bool {
  if body.length() < 5 {
    return false
  }
  if body[0].to_int() > 3 {
    return false
  }
  let mut length = 0
  for i in 1..<5 {
    length = (length << 8) | body[i].to_int()
  }
  length >= 0 && length + 5 <= body.length()
}

///|
/// Whether any envelope in a streaming body says it is compressed. A peer that flags one
/// without naming an encoding in the headers has sent a body this client cannot read.
fn any_compressed(body : Bytes) -> Bool {
  let (envelopes, _at) = split_envelopes(body)
  for envelope in envelopes {
    if envelope.is_compressed() {
      return true
    }
  }
  false
}

///|
/// The reply's protocol headers, checked before its body is read. A codec the caller did not
/// ask for, a content type that is not a Connect body at all, and an encoding the caller did
/// not offer are all failures of the exchange, not of the service.
fn check_response(
  content : Content,
  headers : Array[@header.Header],
  compressed : Bool,
) -> Unit raise CallFailed {
  let violation = (status : @wire.Status, why : String) => {
    raise CallFailed({
      status,
      message: why,
      details: [],
      headers: reply_headers(headers),
      trailers: [],
      payloads: [],
    })
  }
  match header_of(headers, "content-type") {
    None => violation(Unknown, "the reply has no content type")
    Some(text) =>
      match Content::parse(text) {
        None => violation(Unknown, "the reply is not a Connect body")
        Some(actual) =>
          if actual != content {
            violation(
              Internal,
              "the reply is in a codec this call did not ask for",
            )
          }
      }
  }
  match header_of(headers, "content-encoding") {
    Some(name) =>
      if !known_compression(name) {
        violation(
          Internal,
          "the reply uses an encoding this client cannot read",
        )
      }
    None => ()
  }
  match header_of(headers, "connect-content-encoding") {
    Some(name) =>
      if !known_compression(name) {
        violation(
          Internal,
          "the stream uses an encoding this client cannot read",
        )
      } else if compressed && name == "identity" {
        violation(
          Internal,
          "a message is compressed but the stream says it is not",
        )
      }
    None =>
      if compressed {
        violation(Internal, "a message is compressed but no encoding was named")
      }
  }
}

///|
/// The envelope that closes a streaming request. Its payload is the end-stream message, which
/// the protocol writes as JSON whatever the body's codec is: it is the protocol's own message,
/// not the service's, so `{}` is what both ends read.
fn end_envelope(content : Content) -> Bytes {
  ignore(content)
  encode_envelope(b"{}", flags=flag_end_stream)
}

///|
/// The headers a call sends, with the deadline it asked for when it asked for one.
fn with_timeout(
  headers : Array[@header.Header],
  timeout : Int32?,
) -> Array[@header.Header] {
  match timeout {
    Some(millis) =>
      append(headers, {
        name: b"connect-timeout-ms",
        value: @utf8.encode(millis.to_string()),
      })
    None => headers
  }
}

///|
/// One message as an envelope, compressed with the request's encoding when it has one.
fn envelope_of(encoding : String?, message : Bytes) -> Bytes {
  let name = compression_of(encoding)
  if name == "identity" {
    encode_envelope(message)
  } else {
    encode_envelope(encode_compression(name, message), flags=flag_compressed)
  }
}

///|
/// A unary reply's headers, split into the ones that are headers and the ones a `Trailer-`
/// prefix marks as trailing metadata. That prefix is how the protocol gives a call whose body
/// is a single message a trailer channel without chunking it.
fn split_unary_headers(
  headers : Array[@header.Header],
) -> (Array[@header.Header], Array[@header.Header]) {
  let plain : Array[@header.Header] = []
  let trailers : Array[@header.Header] = []
  for h in headers {
    if @utf8.decode_lossy(h.name).to_lower().has_prefix("trailer-") {
      trailers.push({ name: h.name[8:].to_owned(), value: h.value, })
    } else {
      plain.push(h)
    }
  }
  (plain, trailers)
}

///|
/// The headers a call sends: the content type the body is in, what the caller reads back, the
/// encoding it compressed the request with, and its metadata.
fn request_headers(
  content : Content,
  metadata : Array[@header.Header],
  encoding : String?,
  accept : Array[String],
) -> Array[@header.Header] {
  let out : Array[@header.Header] = [
    { name: b"content-type", value: @utf8.encode(content.text()), },
    { name: b"connect-protocol-version", value: b"1", },
    { name: b"connect-accept-encoding", value: @utf8.encode(join(accept)), },
  ]
  // The protocol names the request's encoding differently by shape: a unary body is compressed
  // whole and says so with `content-encoding`, while a streaming one compresses each envelope
  // and names the algorithm with `connect-content-encoding`.
  match encoding {
    Some(name) =>
      out.push({
        name: if content.streaming {
          b"connect-content-encoding"
        } else {
          b"content-encoding"
        },
        value: @utf8.encode(name),
      })
    None => ()
  }
  for h in metadata {
    out.push(h)
  }
  out
}

///|
/// A comma-separated list, which is how an encoding list travels.
fn join(names : Array[String]) -> String {
  let mut out = ""
  for name in names {
    out = if out.length() == 0 { name } else { out + "," + name }
  }
  out
}
