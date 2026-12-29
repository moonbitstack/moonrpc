///|
/// A client-streaming call: every request message out as a run of envelopes, and one reply
/// back. The reply is a unary one — the protocol says so — with its trailing metadata in the
/// `Trailer-` headers, the same shape a unary call's reply has.
pub async fn[T : Transport] Client::client_stream(
  self : Client[T],
  path : String,
  requests : Array[Bytes],
  content~ : Content = { codec: Proto, streaming: true, },
  metadata~ : Array[@header.Header] = [],
  encoding? : String,
  accept~ : Array[String] = [],
  timeout_millis? : Int32,
) -> Reply {
  let body = Buffer()
  for request in requests {
    body.write_bytesview(envelope_of(encoding, request))
  }
  body.write_bytesview(end_envelope(content))
  let (status, raw_headers, answer) = self.transport.post(
    path,
    content,
    body.to_bytes(),
    with_timeout(
      request_headers(content, metadata, encoding, accept),
      timeout_millis,
    ),
  )
  let (headers, trailers) = split_unary_headers(raw_headers)
  if status != 200 {
    raise CallFailed(
      failure_of(status, answer, headers, trailers_without_error(trailers)),
    )
  }
  check_response(content, headers, any_compressed(answer))
  // The protocol lets a client-streaming reply be either one bare message or a run of
  // envelopes holding one message; the reference implementations write the second, and a
  // reader that knew only the first would read the envelope's five-octet header as content.
  // A failure answers with envelopes too — often only the end-stream one — so the stream is
  // read before the reply's cardinality is judged.
  let reply = if looks_enveloped(answer) {
    let (messages, stream_trailers) = read_stream(
      answer,
      response_encoding(raw_headers, true),
    )
    finish_stream(
      headers,
      messages,
      if stream_trailers.length() > 0 {
        stream_trailers
      } else {
        trailers
      },
    )
  } else {
    {
      messages: [decode_reply(headers, answer)],
      headers: reply_headers(headers),
      trailers,
    }
  }
  // A client-streaming call has exactly one answer. Zero or two is a broken exchange rather
  // than an application error, which the protocol names with `unimplemented`.
  if reply.messages.length() != 1 {
    raise CallFailed({
      status: Unimplemented,
      message: "a client-streaming call must answer exactly one message",
      details: [],
      headers: reply.headers,
      trailers: reply.trailers,
      payloads: [],
    })
  }
  reply
}

///|
/// A bidirectional call: the same request body as a client-streaming one, and a run of reply
/// envelopes closed by the end-stream envelope. A caller that sends everything before it reads
/// anything sees the same answers, in the same order, as one that reads as it goes.
pub async fn[T : Transport] Client::bidi(
  self : Client[T],
  path : String,
  requests : Array[Bytes],
  content~ : Content = { codec: Proto, streaming: true, },
  metadata~ : Array[@header.Header] = [],
  encoding? : String,
  accept~ : Array[String] = [],
  timeout_millis? : Int32,
) -> Reply {
  let body = Buffer()
  for request in requests {
    body.write_bytesview(envelope_of(encoding, request))
  }
  body.write_bytesview(end_envelope(content))
  let (status, raw_headers, answer) = self.transport.post(
    path,
    content,
    body.to_bytes(),
    with_timeout(
      request_headers(content, metadata, encoding, accept),
      timeout_millis,
    ),
  )
  if status != 200 {
    raise CallFailed(failure_of(status, answer, raw_headers, []))
  }
  let (headers, unary_trailers) = split_unary_headers(raw_headers)
  check_response(content, headers, any_compressed(answer))
  let (messages, trailers) = read_stream(
    answer,
    response_encoding(raw_headers, true),
  )
  finish_stream(
    headers,
    messages,
    if trailers.length() > 0 {
      trailers
    } else {
      unary_trailers
    },
  )
}

///|
fn append(
  headers : Array[@header.Header],
  extra : @header.Header,
) -> Array[@header.Header] {
  let out = []
  for h in headers {
    out.push(h)
  }
  out.push(extra)
  out
}

///|
fn trailers_without_error(
  trailers : Array[@header.Header],
) -> Array[@header.Header] {
  let out = []
  for h in trailers {
    if @utf8.decode_lossy(h.name) != "connect-error" {
      out.push(h)
    }
  }
  out
}

///|
/// The failure a reply stands for: the code and message from the body, the details the body
/// lists, and the metadata that came with it.
fn failure_of(
  status_code : Int32,
  body : Bytes,
  headers : Array[@header.Header],
  trailers : Array[@header.Header],
) -> Failure {
  // An error body is compressed like any other response body. The header that says so is a
  // protocol header, so it is still in `headers` here rather than filtered out.
  let name = compression_of(header_of(headers, "content-encoding"))
  let plain = match decode_compression(name, body) {
    Some(bytes) => bytes
    None => body
  }
  let value = @moonjson.loads(
    @utf8.decode_lossy(plain)[:],
    flavor=@moonjson.strict,
  ) catch {
    _ => Json::null()
  }
  // A body with a missing, null or unrecognized code is not a well-formed error. The HTTP
  // status is then the only code the exchange carried, and the protocol's implementations
  // fall back to it rather than inventing `unknown`.
  let fallback = status_of_http(status_code)
  let (status, message) = match value {
    Object(members) => {
      let code = match members.get("code") {
        Some(String(name)) => {
          let named = status_of_code(name)
          if named == Unknown && name != "unknown" {
            fallback
          } else {
            named
          }
        }
        _ => fallback
      }
      let message = match members.get("message") {
        Some(String(text)) => text
        _ => ""
      }
      (code, message)
    }
    _ => (fallback, "")
  }
  {
    status,
    message,
    details: error_details(value),
    headers: reply_headers(headers),
    trailers,
    payloads: [],
  }
}

///|
/// The status an HTTP status stands for when there is no error body, by the mapping the
/// protocol's own implementations use.
fn status_of_http(status : Int32) -> @wire.Status {
  match status {
    // A 400 is an internal failure: a Connect client that sent a well-formed request cannot
    // be the one at fault for the shape of the reply. The other unmapped statuses — 409, 412,
    // 413, 415, 431, 505 — have no protocol meaning and stay `unknown`.
    400 => @wire.Status::Internal
    401 => @wire.Status::Unauthenticated
    403 => @wire.Status::PermissionDenied
    404 => @wire.Status::Unimplemented
    429 | 502 | 503 | 504 => @wire.Status::Unavailable
    _ => @wire.Status::Unknown
  }
}
