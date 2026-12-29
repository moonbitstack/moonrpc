///|
/// Whether the call is over: the end-stream envelope has been written, so the driver can end
/// the response without waiting for the request to end.
pub fn Session::closed(self : Session) -> Bool {
  self.closed
}

///|
pub fn Session::streaming(self : Session) -> Bool {
  self.content.streaming
}

///|
/// Whether the call was refused before a handler could run. A driver asks this before sending a
/// head: a refused streaming call carries its whole answer in `finish`, not in `head`.
pub fn Session::refused(self : Session) -> Bool {
  self.refuse is Some(_)
}

///|
/// The head to send now, for a streaming call. A non-streaming call's status is not known until
/// its handler has run, so its driver waits for `finish` instead.
pub fn Session::head(self : Session) -> Response {
  match self.refuse {
    Some((status, message, http)) =>
      failure(self.content, status, message, http~)
    None => {
      let headers = response_headers(self.ctx, self.content)
      let name = choose_encoding(self.headers)
      if name != "identity" {
        headers.push({
          name: b"connect-content-encoding",
          value: @utf8.encode(name),
        })
      }
      { status: 200, headers, body: b"", }
    }
  }
}

///|
/// Take the next piece of the request body and hand back whatever may be written now: the
/// envelopes answering the messages that just became whole. A piece that ends in the middle of
/// an envelope answers nothing, and the rest of it waits for the next piece.
pub fn Session::feed(self : Session, data : Bytes) -> Bytes {
  if self.refuse is Some(_) || self.failure is Some(_) {
    return b""
  }
  if !self.content.streaming {
    self.body.write_bytesview(data)
    return b""
  }
  self.pending.write_bytesview(data)
  let out = Buffer()
  for ;; {
    let whole = self.pending.to_bytes()
    let (envelope, next) = match decode_envelope(whole[:]) {
      Some(pair) => pair
      None => break
    }
    let rest = whole[next:].to_owned()
    self.pending.reset()
    self.pending.write_bytesview(rest)
    if envelope.is_end_stream() {
      self.ended = true
      match self.bidi {
        Some(handler) =>
          for reply in (handler.on_end)() {
            self.write_reply(out, reply)
          }
        None => ()
      }
      break
    }
    let payload = match self.inflate(envelope) {
      Some(bytes) => bytes
      None => break
    }
    let message = match self.decode(payload) {
      Some(m) => m
      None => break
    }
    self.dispatch(message, out)
    // A handler that failed while reading has said the last word on this call; the caller gets
    // the end marker now rather than after it decides to stop sending.
    if self.ctx.status_fail is Some(_) && self.failure is None {
      self.write_end(out)
      break
    }
  }
  out.to_bytes()
}

///|
/// End the call and hand back the rest of the answer: the replies a handler still owes, and the
/// end-stream envelope that closes the call with its outcome.
pub fn Session::finish(self : Session) -> Response {
  match self.refuse {
    Some((status, message, http)) =>
      return failure(self.content, status, message, http~)
    None => ()
  }
  match self.failure {
    Some((status, message)) =>
      // Streaming already sent its head, so the outcome travels in the end envelope instead.
      if !self.content.streaming {
        return failure(
          self.content,
          status,
          message,
          headers=self.ctx.resp_headers,
          trailers=self.ctx.resp_trailers,
        )
      }
    None => ()
  }
  if !self.content.streaming {
    return self.finish_unary()
  }
  self.finish_streaming()
}

///|
/// The payload of an envelope, inflated when the caller compressed it.
fn Session::inflate(self : Session, envelope : Envelope) -> Bytes? {
  if !envelope.is_compressed() {
    return Some(envelope.payload)
  }
  let name = match header_value(self.headers, b"connect-content-encoding") {
    Some(text) => text.to_lower()
    None => "identity"
  }
  if name == "identity" || !known_compression(name) {
    // A message flagged as compressed on a call that declared no encoding it decodes is a
    // disagreement between the envelope and the head, not a feature this server lacks.
    self.failure = Some(
      (
        @wire.Status::Internal,
        "a compressed message arrived, but the call named no encoding",
      ),
    )
    return None
  }
  match decode_compression(name, envelope.payload) {
    Some(bytes) => Some(bytes)
    None => {
      self.failure = Some(
        (@wire.Status::Internal, "a compressed message would not inflate"),
      )
      None
    }
  }
}

///|
fn Session::output_name(self : Session) -> String {
  match self.route {
    Some(r) => r.output
    None => ""
  }
}

///|
fn Session::decode(self : Session, payload : Bytes) -> Bytes? {
  let name = match self.route {
    Some(r) => r.input
    None => ""
  }
  let decoded : Result[Bytes, Error] = Ok(
    self.server.decode_message(payload, self.content.codec, name),
  ) catch {
    e => Err(e)
  }
  match decoded {
    Ok(bytes) => Some(bytes)
    Err(e) => {
      self.failure = Some((status_of_error(e), message_of_error(e)))
      None
    }
  }
}

///|
fn Session::dispatch(self : Session, message : Bytes, out : Buffer) -> Unit {
  match self.route {
    None => ()
    Some(route) =>
      match route.handler {
        Bidi(_) =>
          match self.bidi {
            Some(handler) =>
              for reply in (handler.on_message)(message) {
                self.write_reply(out, reply)
              }
            None => ()
          }
        ClientStreaming(_) => self.messages.push(message)
        _ =>
          // Unary and server-streaming take one request message; a second one is the caller's
          // mistake, and it is left for `finish` to notice.
          self.messages.push(message)
      }
  }
}

///|
/// One reply as an envelope, in the caller's codec and compression.
fn Session::write_reply(self : Session, out : Buffer, reply : Bytes) -> Unit {
  let encoded = self.server.encode_message(
    reply,
    self.content.codec,
    self.output_name(),
  ) catch {
    e => {
      self.failure = Some((status_of_error(e), message_of_error(e)))
      return
    }
  }
  let (payload, flags) = maybe_compress(self.headers, encoded, b'\x00')
  out.write_bytesview(encode_envelope(payload, flags~))
}

///|
fn Session::finish_unary(self : Session) -> Response {
  // A unary body is compressed as a whole — `content-encoding` — where a streaming body is
  // compressed envelope by envelope. The header names the algorithm for the one message this
  // call carries.
  let raw = self.body.to_bytes()
  let bytes = match header_value(self.headers, b"content-encoding") {
    Some(text) => {
      let name = text.to_lower()
      if name == "identity" {
        raw
      } else if !known_compression(name) {
        // An encoding this server does not read leaves the body unusable, which is what the
        // protocol's `unimplemented` is for.
        self.failure = Some(
          (
            @wire.Status::Unimplemented,
            "this server does not decode that content encoding",
          ),
        )
        b""
      } else {
        match decode_compression(name, raw) {
          Some(plain) => plain
          None => {
            self.failure = Some(
              (@wire.Status::Internal, "the request body would not inflate"),
            )
            b""
          }
        }
      }
    }
    None => raw
  }
  let messages : Array[Bytes] = []
  if self.failure is None {
    match self.decode(bytes) {
      Some(m) => messages.push(m)
      None => ()
    }
  }
  match self.failure {
    Some((status, msg)) =>
      return failure(
        self.content,
        status,
        msg,
        headers=self.ctx.resp_headers,
        trailers=self.ctx.resp_trailers,
      )
    None => ()
  }
  let replies = match self.run(messages) {
    Some(r) => r
    None =>
      return failure(
        self.content,
        Internal,
        "the handler did not answer",
        headers=self.ctx.resp_headers,
        trailers=self.ctx.resp_trailers,
      )
  }
  let (status, why) = self.outcome()
  if status != @wire.Status::Ok {
    return failure(
      self.content,
      status,
      why,
      details=self.details(),
      headers=self.ctx.resp_headers,
      trailers=self.ctx.resp_trailers,
    )
  }
  guard replies.length() > 0 else {
    return failure(
      self.content,
      Internal,
      "the handler answered nothing",
      headers=self.ctx.resp_headers,
      trailers=self.ctx.resp_trailers,
    )
  }
  let encoded = self.server.encode_message(
    replies[0],
    self.content.codec,
    self.output_name(),
  ) catch {
    e =>
      return failure(
        self.content,
        status_of_error(e),
        message_of_error(e),
        headers=self.ctx.resp_headers,
        trailers=self.ctx.resp_trailers,
      )
  }
  let (body, _) = maybe_compress(self.headers, encoded, b'\x00')
  let headers = response_headers(self.ctx, self.content)
  let name = choose_encoding(self.headers)
  if name != "identity" {
    headers.push({ name: b"content-encoding", value: @utf8.encode(name), })
  }
  { status: 200, headers, body, }
}
