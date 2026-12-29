///|
fn Session::finish_streaming(self : Session) -> Response {
  let body = Buffer()
  // A call the handler already closed owes nothing more: the rest of the request is not read
  // and the envelopes still waiting for one are not parsed.
  if self.closed {
    let head = self.head()
    return { status: head.status, headers: head.headers, body: b"", }
  }
  if self.pending.to_bytes().length() > 0 && self.failure is None {
    self.failure = Some(
      (@wire.Status::Internal, "a truncated envelope ended the request"),
    )
  }
  // A call whose request ended badly is not one the handler gets to close: its `on_end` is for
  // "the caller is done", and a truncated body is not that.
  if !self.ended && self.failure is None {
    self.ended = true
    match self.bidi {
      Some(handler) =>
        for reply in (handler.on_end)() {
          self.write_reply(body, reply)
        }
      None => ()
    }
  }
  match self.run(self.messages) {
    Some(replies) =>
      for reply in replies {
        self.write_reply(body, reply)
      }
    None => ()
  }
  if !self.closed {
    body.write_bytesview(self.end_marker())
  }
  let head = self.head()
  { status: head.status, headers: head.headers, body: body.to_bytes(), }
}

///|
/// The envelope that closes a streaming call: the outcome, and the trailing metadata a handler
/// attached. Writing it marks the call over, so a second caller — the end of the request, or a
/// failure noticed while the caller was still sending — does not write a second one.
fn Session::end_marker(self : Session) -> Bytes {
  self.closed = true
  let (status, why) = self.outcome()
  let members : Map[String, Json] = Map([])
  if status != @wire.Status::Ok {
    members["error"] = error_json(status, why, details=self.details())
  }
  // A metadata entry is a list of values, not one value: a key may be repeated, and the
  // protocol's own reader decodes `metadata` as a map of string to array.
  let trailing : Map[String, Array[String]] = Map([])
  for h in self.ctx.resp_trailers {
    let name = @utf8.decode_lossy(h.name)
    let value = @utf8.decode_lossy(h.value)
    match trailing.get(name) {
      Some(values) => values.push(value)
      None => trailing[name] = [value]
    }
  }
  if trailing.length() > 0 {
    let encoded : Map[String, Json] = Map([])
    for name, values in trailing {
      let items = []
      for value in values {
        items.push(Json::string(value))
      }
      encoded[name] = Json::array(items)
    }
    members["metadata"] = Json::object(encoded)
  }
  encode_envelope(
    @utf8.encode(@moonjson.dumps(Json::object(members))),
    flags=flag_end_stream,
  )
}

///|
/// Close the call into `out`: the end marker, and nothing after it.
fn Session::write_end(self : Session, out : Buffer) -> Unit {
  out.write_bytesview(self.end_marker())
}

///|
/// The details a handler attached, as the protocol writes them: each is a `google.protobuf.Any`,
/// and the body carries the type's name and the value base64 encoded.
fn Session::details(self : Session) -> Array[(String, Json)] {
  let out = []
  for detail in self.ctx.error_details {
    let any = @protobuf.Any::new()
    @mpproto.decode(detail[:], any) catch {
      _ => ()
    }
    // The protocol writes an error detail's bytes in unpadded base64; a padded value is
    // rejected by a reader that follows it, which is how this was found.
    out.push(
      (last_segment(any.type_url()), Json::string(unpadded(any.value()))),
    )
  }
  out
}

///|
/// `text` without the `=` padding base64 adds, which is the spelling the protocol uses.
fn unpadded(value : Bytes) -> String {
  let text = @base64.encode(value[:])
  let mut end = text.length()
  while end > 0 && text[end - 1] == '=' {
    end = end - 1
  }
  text.exact_view(start=0, end~).to_owned()
}

///|
/// The name a type URL ends with: `type.googleapis.com/pkg.Msg` is `pkg.Msg`.
fn last_segment(url : String) -> String {
  let mut cut = 0
  let mut at = 0
  for ch in url {
    if ch == '/' {
      cut = at + 1
    }
    at = at + 1
  }
  url.exact_view(start=cut, end=url.length()).to_owned()
}

///|
/// What the handler said before it returned, or OK.
fn Session::outcome(self : Session) -> (@wire.Status, String) {
  match self.ctx.status_fail {
    Some((code, why)) => (@wire.Status::of(code), why)
    None =>
      match self.failure {
        Some(f) => f
        None => (@wire.Status::Ok, "")
      }
  }
}

///|
/// Run the handler over the messages collected so far, for the three kinds that answer in one
/// go. A bidirectional handler answers as it reads, so it has nothing left to run.
fn Session::run(self : Session, messages : Array[Bytes]) -> Array[Bytes]? {
  let ctx = self.ctx
  match self.route {
    None => None
    Some(route) =>
      match route.handler {
        Unary(f) => {
          if messages.length() != 1 {
            if self.failure is None {
              self.failure = Some(
                (
                  @wire.Status::Unimplemented,
                  "a unary call carries exactly one message",
                ),
              )
            }
            return None
          }
          Some([f(ctx, messages[0])])
        }
        ServerStreaming(f) => {
          if messages.length() != 1 {
            if self.failure is None {
              self.failure = Some(
                (
                  @wire.Status::Unimplemented,
                  "a server-streaming call carries exactly one request message",
                ),
              )
            }
            return None
          }
          let out = []
          for r in f(ctx, messages[0]) {
            out.push(r)
          }
          Some(out)
        }
        ClientStreaming(f) => Some([f(ctx, messages)])
        Bidi(_) => Some([])
        Pushed(_) => None
      }
  }
}

// -- the whole-request entry point ------------------------------------------

///|
/// Answer one request that arrived whole. It is `start`, one `feed` and `finish` — the shape a
/// driver uses when the body is already in hand, and the shape every test here is written in.
pub fn Server::serve(self : Server, request : Request) -> Response {
  let session = self.start(request.path, request.headers)
  if session.streaming() {
    let head = session.head()
    if session.refused() {
      return head
    }
    let body = session.feed(request.body) + session.finish().body
    { status: head.status, headers: head.headers, body, }
  } else {
    ignore(session.feed(request.body))
    session.finish()
  }
}

///|
fn status_of_error(error : Error) -> @wire.Status {
  match error {
    @wire.StatusError(status, _) => status
    _ => @wire.Status::Internal
  }
}

///|
fn message_of_error(error : Error) -> String {
  match error {
    @wire.StatusError(_, text) => text
    _ => "the handler failed"
  }
}

///|
/// A failure, in the shape the protocol asks for: an HTTP status and a JSON body for a unary
/// call, an end-stream envelope for a streaming one.
fn failure(
  content : Content,
  status : @wire.Status,
  message : String,
  details~ : Array[(String, Json)] = [],
  headers~ : Array[@header.Header] = [],
  trailers~ : Array[@header.Header] = [],
  http~ : Int32 = 0,
) -> Response {
  let body = error_json(status, message, details~)
  let http_status = if http == 0 { http_status_of(status) } else { http }
  if !content.streaming {
    let fields : Array[@header.Header] = [
      { name: b"content-type", value: @utf8.encode("application/json"), },
      { name: b"connect-protocol-version", value: b"1", },
    ]
    // A failure is still an answer from a handler, so the metadata it set travels with it —
    // the initial metadata as itself, the trailing metadata in the spelling a unary reply gives
    // it, which is the only trailer channel a one-message body has.
    for h in headers {
      fields.push(h)
    }
    for h in trailers {
      fields.push({ name: trailer_name(h.name), value: h.value, })
    }
    return {
      status: http_status,
      headers: fields,
      body: @utf8.encode(@moonjson.dumps(body)),
    }
  }
  let end = encode_envelope(
    @utf8.encode(@moonjson.dumps(body)),
    flags=flag_end_stream,
  )
  let headers : Array[@header.Header] = [
    { name: b"content-type", value: @utf8.encode(content.text()), },
    { name: b"connect-protocol-version", value: b"1", },
  ]
  { status: 200, headers, body: end, }
}
