// The reference `ConformanceService`: six methods, answering whatever a test definition asks for
// — a message, an error, headers and trailers — and echoing the request it saw so the suite can
// check that nothing on the way in or out was mangled.
//
// The service is the same code the gRPC suite drives, minus the framing: a handler takes and
// returns wire bytes here, and the Connect dispatch is what puts them on a socket. That is why
// the same file answers over HTTP/1.1 and HTTP/2 without knowing which one it is on.

///|
/// The service, and the schema a JSON caller's body is read with.
pub struct Service {
  schema : @connect.Schema
}

///|
/// Compile the definitions the service is specified by. The `.proto` sources are the ones in
/// `idl/`, generated into `idl.mbt`; compiling them means the JSON codec and the handlers agree
/// on a field number because both come from the same file.
pub fn Service::new() -> Service raise @mpparser.Refused {
  { schema: @connect.Schema::compile(sources()), }
}

///|
pub fn Service::schema(self : Service) -> @connect.Schema {
  self.schema
}

///|
/// The six routes, keyed by the path a Connect caller posts to.
pub fn Service::routes(_self : Service) -> Array[(String, @connect.Route)] {
  [
    (
      unary_path,
      {
        input: unary_request,
        output: unary_response,
        handler: @stream.Handler::Unary((ctx, req) => answer_unary(ctx, req)),
      },
    ),
    (
      server_stream_path,
      {
        input: server_stream_request,
        output: server_stream_response,
        handler: @stream.Handler::ServerStreaming((ctx, req) => {
          answer_server_stream(ctx, req)
        }),
      },
    ),
    (
      client_stream_path,
      {
        input: client_stream_request,
        output: client_stream_response,
        handler: @stream.Handler::ClientStreaming((ctx, messages) => {
          answer_client_stream(ctx, messages)
        }),
      },
    ),
    (
      bidi_path,
      {
        input: bidi_request,
        output: bidi_response,
        handler: @stream.Handler::Bidi(ctx => bidi_handler(ctx)),
      },
    ),
    (
      idempotent_path,
      {
        input: idempotent_request,
        output: idempotent_response,
        handler: @stream.Handler::Unary((ctx, req) => {
          answer_idempotent_unary(ctx, req)
        }),
      },
    ),
    (
      unimplemented_path,
      {
        input: unimplemented_request,
        output: unimplemented_response,
        handler: @stream.Handler::Unary((ctx, _req) => {
          ctx.fail(
            @wire.Status::code(@wire.Status::Unimplemented),
            "this method is not implemented",
          )
          b""
        }),
      },
    ),
  ]
}

// -- where each method lives -------------------------------------------------

///|
let service_prefix : String = "/connectrpc.conformance.v1.ConformanceService/"

///|
let unary_path : String = service_prefix + "Unary"

///|
let server_stream_path : String = service_prefix + "ServerStream"

///|
let client_stream_path : String = service_prefix + "ClientStream"

///|
let bidi_path : String = service_prefix + "BidiStream"

///|
let idempotent_path : String = service_prefix + "IdempotentUnary"

///|
let unimplemented_path : String = service_prefix + "Unimplemented"

// -- the message each method takes and gives --------------------------------

///|
let package_prefix : String = ".connectrpc.conformance.v1."

///|
let unary_request : String = package_prefix + "UnaryRequest"

///|
let unary_response : String = package_prefix + "UnaryResponse"

///|
let server_stream_request : String = package_prefix + "ServerStreamRequest"

///|
let server_stream_response : String = package_prefix + "ServerStreamResponse"

///|
let client_stream_request : String = package_prefix + "ClientStreamRequest"

///|
let client_stream_response : String = package_prefix + "ClientStreamResponse"

///|
let bidi_request : String = package_prefix + "BidiStreamRequest"

///|
let bidi_response : String = package_prefix + "BidiStreamResponse"

///|
let idempotent_request : String = package_prefix + "IdempotentUnaryRequest"

///|
let idempotent_response : String = package_prefix + "IdempotentUnaryResponse"

///|
let unimplemented_request : String = package_prefix + "UnimplementedRequest"

///|
let unimplemented_response : String = package_prefix + "UnimplementedResponse"

///|
/// The `type_url` a request is echoed under, which is what a reader uses to decode it again.
fn type_url(message : String) -> String {
  "type.googleapis.com/connectrpc.conformance.v1." + message
}

// -- the handlers ------------------------------------------------------------

///|
/// One message back, or the error the definition named.
fn answer_unary(ctx : @stream.RpcContext, request : Bytes) -> Bytes {
  answer_unary_as(ctx, request, "UnaryRequest")
}

///|
/// The idempotent method echoes its request too, but the `Any` in `request_info` has to name
/// `IdempotentUnaryRequest`: the two messages share a shape on the wire, and a type URL that
/// guessed the more common one would fail the suite's round-trip comparison.
fn answer_idempotent_unary(ctx : @stream.RpcContext, request : Bytes) -> Bytes {
  answer_unary_as(ctx, request, "IdempotentUnaryRequest")
}

///|
fn answer_unary_as(
  ctx : @stream.RpcContext,
  request : Bytes,
  request_name : String,
) -> Bytes {
  let definition = decode_unary_def(definition_of(request))
  apply_headers(ctx, definition.headers)
  apply_trailers(ctx, definition.trailers)
  let info = encode_request_info(
    seen_headers(ctx),
    ctx.deadline_millis,
    [request],
    type_url(request_name),
  )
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
/// The messages a definition asked for, in order, the first one carrying the request echo.
fn answer_server_stream(
  ctx : @stream.RpcContext,
  request : Bytes,
) -> Array[Bytes] {
  let definition = decode_stream_def(definition_of(request))
  apply_headers(ctx, definition.headers)
  apply_trailers(ctx, definition.trailers)
  let out : Array[Bytes] = []
  if too_late(ctx, definition.delay_ms) {
    ctx.fail(code_deadline_exceeded, "the deadline passed before the response")
    return out
  }
  for i = 0; i < definition.data.length(); i = i + 1 {
    let info = if i == 0 {
      encode_request_info(
        seen_headers(ctx),
        ctx.deadline_millis,
        [request],
        type_url("ServerStreamRequest"),
      )
    } else {
      b""
    }
    out.push(
      encode_payload_response(encode_payload(definition.data[i], true, info)),
    )
  }
  // An error is raised after the messages, which is where the specification puts it. The
  // request echo travels in the error only when the call sent no message: with data, the echo
  // already went out in the first reply, and a second copy is a detail the suite does not
  // expect — it counts them.
  match definition.error {
    Some(error) =>
      fail_with(
        ctx,
        error,
        if definition.data.length() == 0 {
          encode_request_info(
            seen_headers(ctx),
            ctx.deadline_millis,
            [request],
            type_url("ServerStreamRequest"),
          )
        } else {
          b""
        },
      )
    None => ()
  }
  out
}
