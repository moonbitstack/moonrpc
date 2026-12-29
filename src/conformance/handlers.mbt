///|
/// One message back, echoing every request the caller sent.
fn answer_client_stream(
  ctx : @stream.RpcContext,
  messages : Array[Bytes],
) -> Bytes {
  let definition = if messages.length() > 0 {
    decode_unary_def(definition_of(messages[0]))
  } else {
    empty_unary_def()
  }
  apply_headers(ctx, definition.headers)
  apply_trailers(ctx, definition.trailers)
  let info = encode_request_info(
    seen_headers(ctx),
    ctx.deadline_millis,
    messages,
    type_url("ClientStreamRequest"),
  )
  if too_late(ctx, definition.delay_ms) {
    ctx.fail(code_deadline_exceeded, "the deadline passed before the response")
    return b""
  }
  if too_late(ctx, definition.delay_ms) {
    ctx.fail(code_deadline_exceeded, "the deadline passed before the response")
    return b""
  }
  match definition.error {
    Some(error) => {
      fail_with(ctx, error, info)
      b""
    }
    None =>
      encode_payload_response(
        encode_payload(definition.data, definition.has_data, info),
      )
  }
}

///|
/// A bidirectional call: one answer per request when the definition asked for full duplex, and
/// the whole set once the caller has finished when it did not.
fn bidi_handler(ctx : @stream.RpcContext) -> @stream.BidiHandler {
  let definition : Ref[StreamDef?] = Ref(None)
  let duplex : Ref[Bool] = Ref(false)
  let received : Ref[Array[Bytes]] = Ref([])
  let index : Ref[Int32] = Ref(0)
  let set_up : Ref[Bool] = Ref(false)
  // Whether the definition's error has already closed the call, so that the end of the stream
  // does not raise it a second time.
  let raised : Ref[Bool] = Ref(false)
  let echo = fn() -> Bytes {
    encode_request_info(
      seen_headers(ctx),
      ctx.deadline_millis,
      received.val,
      type_url("BidiStreamRequest"),
    )
  }
  // A full-duplex reply echoes the request it answers and nothing else: the headers and the
  // deadline belong to the call, so they travel only in the first reply.
  let echo_one = fn(request : Bytes) -> Bytes {
    encode_request_info([], None, [request], type_url("BidiStreamRequest"))
  }
  @stream.BidiHandler::{
    on_message: request => {
      if !set_up.val {
        set_up.val = true
        let parsed = decode_stream_def(definition_of(request))
        duplex.val = full_duplex_of(request)
        apply_headers(ctx, parsed.headers)
        apply_trailers(ctx, parsed.trailers)
        definition.val = Some(parsed)
      }
      let parsed = match definition.val {
        Some(d) => d
        None => return []
      }
      if duplex.val {
        if too_late(ctx, parsed.delay_ms) {
          ctx.fail(
            code_deadline_exceeded, "the deadline passed before the response",
          )
          return []
        }
        // One request, one answer: this is the case a whole-body dispatch cannot serve.
        received.val = [request]
        let at = index.val
        if at < parsed.data.length() {
          index.val = at + 1
          let info = if at == 0 { echo() } else { echo_one(request) }
          [encode_payload_response(encode_payload(parsed.data[at], true, info))]
        } else {
          // The definition's messages are all answered, so the error it asked for is what is
          // left to send — one message too many is how a full-duplex caller asks for it.
          match parsed.error {
            Some(error) => {
              raised.val = true
              // An echo travels in the error only when no message went out before it.
              fail_with(ctx, error, if at == 0 { echo() } else { b"" })
              []
            }
            None => []
          }
        }
      } else {
        received.val.push(request)
        []
      }
    },
    on_end: () => {
      let parsed = match definition.val {
        Some(d) => d
        None => empty_stream_def()
      }
      let out : Array[Bytes] = []
      if too_late(ctx, parsed.delay_ms) {
        ctx.fail(
          code_deadline_exceeded, "the deadline passed before the response",
        )
        return out
      }
      // Whatever has not been answered yet: for a half-duplex call that is the whole set, and
      // for a full-duplex one whose caller stopped early it is the tail.
      let from = index.val
      index.val = parsed.data.length()
      for i = from; i < parsed.data.length(); i = i + 1 {
        let info = if i == 0 { echo() } else { b"" }
        out.push(
          encode_payload_response(encode_payload(parsed.data[i], true, info)),
        )
      }
      match parsed.error {
        // A half-duplex call raises its error once the caller has finished, whether or not it
        // sent messages first; a full-duplex one has already raised it, or has none to raise.
        Some(error) =>
          if !raised.val {
            raised.val = true
            fail_with(
              ctx,
              error,
              if from == 0 && parsed.data.length() == 0 {
                echo()
              } else {
                b""
              },
            )
          }
        None => ()
      }
      out
    },
  }
}

///|
/// Whether a response that waits `delay_ms` would arrive after the caller's deadline. A server
/// that slept would find out the same way — by waking up too late — and the answer it must give
/// is the same, so the wait is not performed to reach it.
fn too_late(ctx : @stream.RpcContext, delay_ms : Int32) -> Bool {
  if delay_ms <= 0 {
    return false
  }
  match ctx.deadline_millis {
    Some(deadline) => delay_ms > deadline
    None => false
  }
}

///|
/// The code a missed deadline carries: `CODE_DEADLINE_EXCEEDED`.
let code_deadline_exceeded : Int32 = 4

///|
/// Fail the call the way a definition asked, with the request echo attached as a detail: the
/// suite compares that detail against what it sent, so an error without one is an error it
/// cannot check.
fn fail_with(ctx : @stream.RpcContext, error : ErrorSpec, info : Bytes) -> Unit {
  if info.length() > 0 {
    ctx.error_details.push(
      encode_any(type_url("ConformancePayload.RequestInfo"), info),
    )
  }
  ctx.fail(error.code, message_text(error))
}

///|
/// The text an error carries. An error with no message of its own is sent with an empty one,
/// which the suite treats as "do not check".
fn message_text(error : ErrorSpec) -> String {
  match error.message {
    Some(text) => text
    None => ""
  }
}

///|
/// A definition that asks for nothing, which is what a request without one means.
fn empty_unary_def() -> UnaryDef {
  {
    headers: [],
    data: b"",
    has_data: false,
    error: None,
    trailers: [],
    delay_ms: 0,
  }
}

///|
fn empty_stream_def() -> StreamDef {
  { headers: [], data: [], delay_ms: 0, error: None, trailers: [], }
}
