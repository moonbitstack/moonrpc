// The Connect server: one request in, one response out. It is a pure function over bytes —
// the request's head, its body, and the handler a path was registered with — so the same
// dispatch serves HTTP/1.1 and HTTP/2, and a test needs no socket.
//
// A unary call is one message in the body and one in the reply, with the outcome in the HTTP
// status. A streaming call is a run of envelopes, closed by the end-stream envelope, with the
// outcome in that envelope's JSON. The two are different enough that they are separate paths
// here too.

///|
/// One HTTP request as the engine sees it: the `:path` it arrived on, the headers, and the
/// whole body.
pub(all) struct Request {
  path : String
  headers : Array[@header.Header]
  body : Bytes
}

///|
/// The answer: an HTTP status, headers, and the body, already framed.
pub(all) struct Response {
  status : Int32
  headers : Array[@header.Header]
  body : Bytes
}

///|
/// A method a server answers, and the message types its body decodes to. The type names are
/// what a JSON body is read and written with; a method registered without them speaks the
/// binary codec only, and answers a JSON caller with `unimplemented` rather than guessing.
pub(all) struct Route {
  input : String
  output : String
  handler : @stream.Handler
}

///|
/// What a Connect server needs: the methods, and the schema a JSON body is read with.
pub struct Server {
  routes : Map[String, Route]
  schema : Schema
}

///|
pub fn Server::new(schema~ : Schema = Schema::empty()) -> Server {
  { routes: Map([]), schema, }
}

///|
/// Register a method. The four kinds are the same four gRPC has, and a handler is the same
/// shape, so a service written for one transport is served by the other without a second
/// copy of its logic.
pub fn Server::add(self : Server, path : String, route : Route) -> Unit {
  self.routes[path] = route
}

///|
/// The value of the first header named `name`.
fn header_value(headers : Array[@header.Header], name : Bytes) -> String? {
  for h in headers {
    if h.name == name {
      return Some(@utf8.decode_lossy(h.value))
    }
  }
  None
}

///|
/// The headers that are the call's metadata: everything but the HTTP's own and the protocol's
/// own, with a `-bin` value decoded from base64 as gRPC metadata is.
fn metadata_of(headers : Array[@header.Header]) -> Array[@header.Header] {
  let out : Array[@header.Header] = []
  for h in headers {
    let name = @utf8.decode_lossy(h.name)
    if name.has_prefix(":") ||
      name == "content-type" ||
      name == "content-length" ||
      name == "host" ||
      name == "connection" ||
      name == "transfer-encoding" ||
      name == "te" ||
      name == "accept" ||
      name == "accept-encoding" ||
      name == "user-agent" ||
      name.has_prefix("connect-") {
      continue
    }
    out.push({
      name: h.name,
      value: @wire.metadata_value_from_wire(h.name, h.value),
    })
  }
  out
}

///|
/// The context a handler sees: the path, the caller's metadata, the deadline the caller asked
/// for, and the slots it fills before returning.
fn context_of(
  path : String,
  headers : Array[@header.Header],
) -> @stream.RpcContext {
  // Connect names the deadline `connect-timeout-ms`; `grpc-timeout` is the other protocol's.
  let timeout = match header_value(headers, b"connect-timeout-ms") {
    Some(text) => parse_millis(text)
    None => None
  }
  {
    path,
    metadata: metadata_of(headers),
    deadline_millis: timeout,
    resp_headers: [],
    resp_trailers: [],
    status_fail: None,
    error_details: [],
    di_scope: None,
    cancel: @stream.CancelToken::new(),
  }
}

///|
/// A `connect-timeout` value in milliseconds, or `None` for a value that is not one.
fn parse_millis(text : String) -> Int32? {
  let result : Result[Int32, Error] = Ok(@string.parse_int(text[:])) catch {
    e => Err(e)
  }
  match result {
    Ok(n) => if n >= 0 { Some(n) } else { None }
    Err(_) => None
  }
}

///|
/// The reply headers a handler asked for, as HTTP headers.
fn response_headers(
  ctx : @stream.RpcContext,
  content : Content,
) -> Array[@header.Header] {
  let out : Array[@header.Header] = [
    { name: b"content-type", value: @utf8.encode(content.text()), },
    { name: b"connect-protocol-version", value: b"1", },
  ]
  for h in ctx.resp_headers {
    out.push(h)
  }
  // A unary reply carries its trailing metadata as response headers named `Trailer-<name>`,
  // which is how the protocol spells a trailer on a call whose body is one message and whose
  // framing is a length rather than a chunk. A reader strips the prefix and hands what is left
  // to the caller as a trailer; without it the entry would read as an ordinary header.
  if !content.streaming {
    for h in ctx.resp_trailers {
      out.push({ name: trailer_name(h.name), value: h.value, })
    }
  }
  out
}

///|
/// The header name a trailer is written under: `Trailer-` and the trailer's own name.
fn trailer_name(name : Bytes) -> Bytes {
  let out = Buffer()
  out.write_bytesview(b"Trailer-")
  out.write_bytesview(name)
  out.to_bytes()
}

///|
/// The wire bytes of one message, from the codec the caller asked for.
fn Server::decode_message(
  self : Server,
  body : Bytes,
  codec : Codec,
  name : String,
) -> Bytes raise {
  match codec {
    Proto => body
    Json => {
      if name.length() == 0 {
        raise @wire.StatusError(
          Unimplemented,
          "this method has no message schema registered for JSON",
        )
      }
      // An absent body is an empty message: proto3 JSON says every field may be omitted, and a
      // message with no fields set writes as nothing at all.
      if body.length() == 0 {
        return b""
      }
      let value = @moonjson.loads(
        @utf8.decode_lossy(body)[:],
        flavor=@moonjson.strict,
      ) catch {
        _ => raise @wire.StatusError(Internal, "the request body is not JSON")
      }
      self.schema.to_bytes(name, value) catch {
        _ =>
          raise @wire.StatusError(
            Internal,
            "the request body does not fit the schema",
          )
      }
    }
  }
}

///|
/// One message as the caller's codec wants it.
fn Server::encode_message(
  self : Server,
  bytes : Bytes,
  codec : Codec,
  name : String,
) -> Bytes raise {
  match codec {
    Proto => bytes
    Json => {
      if name.length() == 0 {
        raise @wire.StatusError(
          Unimplemented,
          "this method has no message schema registered for JSON",
        )
      }
      let value = self.schema.to_json(name, bytes) catch {
        _ =>
          raise @wire.StatusError(Internal, "the reply does not fit the schema")
      }
      @utf8.encode(@moonjson.dumps(value))
    }
  }
}

///|
/// The first encoding the caller offered that this server can write. The order in
/// `connect-accept-encoding` is the caller's preference, so it is the one the reply follows;
/// `identity` is always acceptable but never chosen as a compression.
fn choose_encoding(headers : Array[@header.Header]) -> String {
  match header_value(headers, b"connect-accept-encoding") {
    Some(text) => {
      for part in text.split(",") {
        let name = part.trim(chars=" \t").to_owned().to_lower()
        if name != "identity" && known_compression(name) {
          return name
        }
      }
      "identity"
    }
    None => "identity"
  }
}

///|
/// Compress `body` with the encoding the caller offered, and mark the envelope as compressed
/// when one was used. The same choice is written into the reply's headers by the caller.
fn maybe_compress(
  headers : Array[@header.Header],
  body : Bytes,
  flags : Byte,
) -> (Bytes, Byte) {
  let name = choose_encoding(headers)
  if name == "identity" {
    return (body, flags)
  }
  (
    encode_compression(name, body),
    (flags.to_int() | flag_compressed.to_int()).to_byte(),
  )
}

// -- a call in progress -----------------------------------------------------
//
// `serve` reads a whole request and writes a whole answer, which is right for every call whose
// shape is "one request, then the replies". A bidirectional call is not that shape: the caller
// may send a message and wait for the answer to it before sending the next, and a server that
// waits for the close deadlocks against it. `Session` is the same dispatch cut at the points a
// call actually has: the head is known at the start, a message may arrive at any time, and the
// end is both the last thing read and the last thing written.

///|
/// One call in progress.
struct Session {
  server : Server
  content : Content
  headers : Array[@header.Header]
  ctx : @stream.RpcContext
  route : Route?
  // A failure decided before a handler could run: the caller gets this and nothing else. The
  // third element is the HTTP status to answer with when the error code does not determine it.
  refuse : (@wire.Status, String, Int32)?
  // A non-streaming body is read whole; a streaming one is cut into envelopes as it arrives.
  body : Buffer
  pending : Buffer
  messages : Array[Bytes]
  bidi : @stream.BidiHandler?
  mut failure : (@wire.Status, String)?
  mut ended : Bool
  // Whether the end-stream envelope has been written. A call whose handler fails mid-stream is
  // closed there and then: the caller may still be sending, and waiting for it to stop would
  // deadlock against a caller waiting for the error.
  mut closed : Bool
}

///|
/// Begin a call: work out the codec, find the route, and build the context a handler sees. No
/// handler runs yet — a streaming call has nothing to give it.
pub fn Server::start(
  self : Server,
  path : String,
  headers : Array[@header.Header],
) -> Session {
  let parsed = match header_value(headers, b"content-type") {
    Some(text) => Content::parse(text)
    None => None
  }
  let content = match parsed {
    Some(c) => c
    None => { codec: Proto, streaming: false, }
  }
  let route = self.routes.get(path)
  let ctx = context_of(path, headers)
  let mut refuse : (@wire.Status, String, Int32)? = match parsed {
    Some(_) => None
    // A body in a content type this server does not read is refused as `unknown` — the code the
    // protocol reserves for "the request did not say what kind of body it carries" — with the
    // status a request that named a type it cannot have would get.
    None =>
      Some(
        (
          @wire.Status::Unknown,
          "content-type is not a Connect content type",
          415,
        ),
      )
  }
  if refuse is None {
    match route {
      None =>
        // The protocol answers a path it does not serve with 404, which a caller reads back as
        // `unimplemented`; the status is the part the protocol decides, the code is not.
        refuse = Some(
          (@wire.Status::Unimplemented, "no method at " + path, 404),
        )
      Some(r) =>
        match r.handler {
          Pushed(_) =>
            refuse = Some(
              (
                @wire.Status::Unimplemented,
                "a pushed handler needs a driver that can await it",
                0,
              ),
            )
          _ => ()
        }
    }
  }
  // A bidirectional handler is built now, because its first answer may come before the request
  // ends and there would be nowhere to build it later.
  let bidi = match route {
    Some(r) =>
      match r.handler {
        Bidi(factory) => Some(factory(ctx))
        _ => None
      }
    None => None
  }
  {
    server: self,
    content,
    headers,
    ctx,
    route,
    refuse,
    body: Buffer(),
    pending: Buffer(),
    messages: [],
    bidi,
    failure: None,
    ended: false,
    closed: false,
  }
}
