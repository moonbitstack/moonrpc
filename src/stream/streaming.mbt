// The four gRPC call kinds and the per-call context. A handler is registered as
// one of `Unary` / `ServerStreaming` / `ClientStreaming` / `Bidi`; the server
// engine routes a decoded request stream to it and frames whatever messages it
// produces. Everything here is pure and all-backend — the streaming logic runs
// in-memory on every target, and only the socket driver in `net/` is native.

///|
/// The context surfaced to a handler for one RPC call: the invoked `:path`, the
/// request metadata (custom HEADERS, minus the pseudo- and reserved gRPC headers),
/// the deadline parsed from `grpc-timeout` (in milliseconds, `None` when absent),
/// and mutable slots for response initial metadata and trailing metadata the
/// handler can set before it returns.
pub(all) struct RpcContext {
  path : String
  metadata : Array[@header.Header]
  deadline_millis : Int32?
  resp_headers : Array[@header.Header]
  resp_trailers : Array[@header.Header]
  // Set by a handler that wants to end the call with a non-OK gRPC status
  // (`(code, message)`); the server emits it as the `grpc-status` / `grpc-message`
  // trailer and discards any reply the handler also returned.
  mut status_fail : (Int32, String)?
  // Serialized `google.protobuf.Any` details attached to a non-OK status; the server
  // packs them into a `google.rpc.Status` and emits it as `grpc-status-details-bin`.
  error_details : Array[Bytes]
  mut di_scope : @moondi.Scope?
  cancel : CancelToken
}

///|
/// A context with no path, metadata, or deadline — the placeholder a stream holds
/// until its request HEADERS are decoded.
pub fn RpcContext::empty() -> RpcContext {
  {
    path: "",
    metadata: [],
    deadline_millis: None,
    resp_headers: [],
    resp_trailers: [],
    status_fail: None,
    error_details: [],
    di_scope: None,
    cancel: CancelToken::new(),
  }
}

///|
/// Whether this call has been cancelled (e.g. by peer `RST_STREAM` or deadline).
pub fn RpcContext::is_cancelled(self : RpcContext) -> Bool {
  self.cancel.is_cancelled()
}

///|
/// Derive a child cancellation token that cancels when this call is cancelled.
pub fn RpcContext::child_cancel(self : RpcContext) -> CancelToken {
  self.cancel.child()
}

///|
/// Register a callback invoked if this call is cancelled.
pub fn RpcContext::on_cancel(self : RpcContext, cb : (String?) -> Unit) -> Unit {
  self.cancel.on_cancel(cb)
}

///|
pub fn RpcContext::with_scope(
  self : RpcContext,
  scope : @moondi.Scope,
) -> RpcContext {
  self.di_scope = Some(scope)
  self
}

///|
pub fn RpcContext::di_scope(self : RpcContext) -> @moondi.Scope? {
  self.di_scope
}

///|
#callsite(autofill(loc))
pub fn[T] RpcContext::resolve(
  self : RpcContext,
  key : @moondi.Key[T],
  loc~ : SourceLoc,
) -> T raise {
  match self.di_scope {
    Some(s) => s.get(key, loc~)
    None => fail("RpcContext has no @moondi.Scope bound at \{loc}")
  }
}

///|
/// End the call with a non-OK gRPC status. A handler calls this (e.g.
/// `ctx.fail(Status::code(NotFound), "user 42 does not exist")`) instead of
/// returning a normal reply; the server sends the `grpc-status` / `grpc-message`
/// trailer and drops the reply message. The five common codes have named helpers on
/// [`Status`]; any code is accepted.
pub fn RpcContext::fail(
  self : RpcContext,
  code : Int32,
  message : String,
) -> Unit {
  self.status_fail = Some((code, message))
}

///|
/// Attach a rich-error detail (a serialized `google.protobuf.Any`) to a failing
/// call. The server packs the status code, message, and every detail into a
/// `google.rpc.Status` and sends it base64-encoded in the `grpc-status-details-bin`
/// trailer — gRPC's rich-error channel. Combine with `fail`, which sets the base
/// `grpc-status` / `grpc-message`.
pub fn RpcContext::add_error_detail(self : RpcContext, detail : Bytes) -> Unit {
  self.error_details.push(detail)
}

///|
/// The value of request metadata `name`, or `None`. Names are matched byte-for-byte
/// (gRPC lowercases header names on the wire), so binary `-bin` metadata works too.
pub fn RpcContext::metadata_get(self : RpcContext, name : Bytes) -> Bytes? {
  for h in self.metadata {
    if h.name == name {
      return Some(h.value)
    }
  }
  None
}

///|
/// Add an initial-metadata header to the response. Only takes effect if called
/// before the response HEADERS are flushed (any point inside a unary / server- /
/// client-streaming handler, or inside a bidi factory before the first message).
pub fn RpcContext::add_header(
  self : RpcContext,
  name : Bytes,
  value : Bytes,
) -> Unit {
  self.resp_headers.push({ name, value, })
}

///|
/// Add a trailing-metadata header, sent in the trailer HEADERS alongside
/// `grpc-status`.
pub fn RpcContext::add_trailer(
  self : RpcContext,
  name : Bytes,
  value : Bytes,
) -> Unit {
  self.resp_trailers.push({ name, value, })
}

///|
/// A live bidirectional call. `on_message` is invoked once per fully-received
/// request message and returns the reply messages to send right then; `on_end`
/// runs after the client half-closes and returns the final replies. Both feed the
/// same flow-controlled response stream, so responses interleave with requests.
pub(all) struct BidiHandler {
  on_message : (Bytes) -> Array[Bytes]
  on_end : () -> Array[Bytes]
}

///|
/// The reply side of a call that answers as it goes: hand it messages as they happen with
/// `send`, and close the call with `finish` (its status being whatever the context says,
/// `OK` unless `ctx.fail` was called).
pub(all) struct Responder {
  send : async (Array[Bytes]) -> Unit
  finish : async () -> Unit
}

///|
/// A registered method, in one of gRPC's four cardinalities. The reply shape
/// mirrors the request shape: streaming handlers produce an ordered `Array[Bytes]`
/// of messages, each framed as its own length-prefixed gRPC message on the wire.
///
/// `Pushed` is the shape for a method that owns its response stream: it is handed the
/// call's request messages and a [`Responder`], and answers over time — a subscription
/// such as health `Watch`. Running one needs a driver that can await the handler, so a
/// pure engine left eager answers it `UNIMPLEMENTED` rather than hanging the connection.
pub(all) enum Handler {
  Unary((RpcContext, Bytes) -> Bytes)
  ServerStreaming((RpcContext, Bytes) -> Array[Bytes])
  ClientStreaming((RpcContext, Array[Bytes]) -> Bytes)
  Bidi((RpcContext) -> BidiHandler)
  Pushed(async (RpcContext, Array[Bytes], Responder) -> Unit)
}

///|
/// Parse a `grpc-timeout` value (RFC: up to 8 ASCII digits then a unit —
/// `H`/`M`/`S`/`m`/`u`/`n`) to whole milliseconds, flooring sub-millisecond units.
/// Raises `Refused::BadTimeout` for a malformed value.
pub fn parse_grpc_timeout(v : Bytes) -> Int32 raise Refused {
  if v.length() < 2 {
    raise BadTimeout("grpc-timeout too short")
  }
  // RFC: at most 8 ASCII digits before the unit. More than that is malformed, not a
  // huge deadline — rejecting it also keeps the value inside the 64-bit accumulator.
  if v.length() - 1 > 8 {
    raise BadTimeout("grpc-timeout has more than 8 digits")
  }
  let mut n : Int64 = 0
  for i = 0; i < v.length() - 1; i = i + 1 {
    let c = v[i].to_int()
    if c < 0x30 || c > 0x39 {
      raise BadTimeout("grpc-timeout contains non-digit")
    }
    n = n * 10 + (c - 0x30).to_int64()
  }
  let millis : Int64 = match v[v.length() - 1] {
    b'H' => n * 3600 * 1000
    b'M' => n * 60 * 1000
    b'S' => n * 1000
    b'm' => n
    b'u' => n / 1000
    b'n' => n / 1000000
    _ => raise BadTimeout("grpc-timeout has unknown unit")
  }
  // Clamp to a representable millisecond deadline: an 8-digit hour value exceeds a
  // 32-bit Int, so saturate rather than wrap to a negative (past) deadline.
  if millis > 0x7FFFFFFFL {
    0x7FFFFFFF
  } else {
    millis.to_int()
  }
}
