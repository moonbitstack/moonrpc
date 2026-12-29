// trpc.io's protocol: the envelope its HTTP links put around a call.
//
// tRPC for TypeScript is not the `trpc.group` protocol in `trpc/`. That one is a binary
// framed protocol from Tencent's tRPC; this one is JSON over HTTP, with a batching envelope
// borrowed from JSON-RPC's shape but not its method dispatch: a call names its own path in
// the URL, and the body carries only inputs.
//
// A single call puts its input in the body as-is (or in `?input=`, url-encoded). A batch
// wraps each input in an object keyed by its position — `{"0":<input>,"1":<input>}` — and
// names the procedures in the URL as a comma-separated list with `?batch=1`. The reply is
// the same shape: one item, or an array of them, each either `{"result":{"data":...}}` or
// `{"error":{...}}`.
//
// The transformer is identity here. tRPC's `superjson` transformer wraps every value as
// `{"json": ...}`; a caller that wants that can hand `trpcio` the serialised value and read
// it back the same way, which is what the client's `transformer=` parameter is for.

///|
/// One call as the protocol states it: the procedure's path and its input, or no input at
/// all — a call with nothing to say sends no body and no `input` parameter.
pub(all) struct Call {
  path : String
  input : Json?
  // Whether this call is a mutation. The kind decides the verb, because tRPC's own server
  // refuses both a POST to a query and a GET to a mutation, and a batch travels as one verb
  // for all of its calls: a batch with one mutation in it is a POST.
  mutation : Bool
}

///|
pub fn Call::new(
  path : String,
  input? : Json,
  mutation~ : Bool = false,
) -> Call {
  { path, input, mutation, }
}

///|
/// The procedures a batch names, in the order the reply will answer them.
fn paths_of(calls : Array[Call]) -> String {
  let out = StringBuilder()
  for index, call in calls {
    if index > 0 {
      out.write_char(',')
    }
    out.write_string(call.path)
  }
  out.to_string()
}

///|
/// The body one call sends. A call with no input has no body at all, which is not the same
/// as a body of `null`: the server passes `undefined` for the first and `null` for the second.
pub fn single_body(call : Call) -> String {
  match call.input {
    Some(value) => @moonjson.dumps(value)
    None => ""
  }
}

///|
/// The body a batch sends: one entry per call, keyed by position, with a call that has no
/// input left out rather than written as `null`.
pub fn batch_body(calls : Array[Call]) -> String {
  let out = StringBuilder()
  out.write_char('{')
  let mut first = true
  for index, call in calls {
    match call.input {
      Some(value) => {
        if !first {
          out.write_char(',')
        }
        first = false
        out.write_char('"')
        out.write_string(index.to_string())
        out.write_string("\":")
        out.write_string(@moonjson.dumps(value))
      }
      None => ()
    }
  }
  out.write_char('}')
  out.to_string()
}

///|
/// What one call answered: a value, or the failure the server described.
pub(all) enum Outcome {
  Ok(Json)
  Failed(Failure)
}

///|
/// A tRPC failure as the server states it: the JSON-RPC code, the name of the tRPC code, the
/// HTTP status it maps to, the message, and the procedure it happened in.
pub(all) struct Failure {
  code : Int32
  name : String
  http_status : Int32
  message : String
  path : String
  data : Json
}

///|
/// The name a JSON-RPC code stands for, from tRPC's own table: the codes above -32000 are
/// JSON-RPC's, and the rest are tRPC's, ending in the digits of the HTTP status they carry.
pub fn failure_name(code : Int32) -> String {
  match code {
    -32700 => "PARSE_ERROR"
    -32600 => "BAD_REQUEST"
    -32603 => "INTERNAL_SERVER_ERROR"
    -32001 => "UNAUTHORIZED"
    -32002 => "PAYMENT_REQUIRED"
    -32003 => "FORBIDDEN"
    -32004 => "NOT_FOUND"
    -32005 => "METHOD_NOT_SUPPORTED"
    -32008 => "TIMEOUT"
    -32009 => "CONFLICT"
    -32012 => "PRECONDITION_FAILED"
    -32013 => "PAYLOAD_TOO_LARGE"
    -32015 => "UNSUPPORTED_MEDIA_TYPE"
    -32022 => "UNPROCESSABLE_CONTENT"
    -32028 => "PRECONDITION_REQUIRED"
    -32029 => "TOO_MANY_REQUESTS"
    -32099 => "CLIENT_CLOSED_REQUEST"
    _ => "INTERNAL_SERVER_ERROR"
  }
}

///|
/// The JSON-RPC code a name stands for — the inverse of `failure_name`, used by a server
/// answering in this protocol.
pub fn failure_code(name : String) -> Int32 {
  match name {
    "PARSE_ERROR" => -32700
    "BAD_REQUEST" => -32600
    "UNAUTHORIZED" => -32001
    "PAYMENT_REQUIRED" => -32002
    "FORBIDDEN" => -32003
    "NOT_FOUND" => -32004
    "METHOD_NOT_SUPPORTED" => -32005
    "TIMEOUT" => -32008
    "CONFLICT" => -32009
    "PRECONDITION_FAILED" => -32012
    "PAYLOAD_TOO_LARGE" => -32013
    "UNSUPPORTED_MEDIA_TYPE" => -32015
    "UNPROCESSABLE_CONTENT" => -32022
    "PRECONDITION_REQUIRED" => -32028
    "TOO_MANY_REQUESTS" => -32029
    "CLIENT_CLOSED_REQUEST" => -32099
    _ => -32603
  }
}

///|
/// The HTTP status a tRPC code is carried under. Every one of tRPC's codes is named after an
/// HTTP status, and this is that mapping read the other way.
pub fn failure_status(name : String) -> Int32 {
  match name {
    "PARSE_ERROR" => 400
    "BAD_REQUEST" => 400
    "UNAUTHORIZED" => 401
    "PAYMENT_REQUIRED" => 402
    "FORBIDDEN" => 403
    "NOT_FOUND" => 404
    "METHOD_NOT_SUPPORTED" => 405
    "TIMEOUT" => 408
    "CONFLICT" => 409
    "PRECONDITION_FAILED" => 412
    "PAYLOAD_TOO_LARGE" => 413
    "UNSUPPORTED_MEDIA_TYPE" => 415
    "UNPROCESSABLE_CONTENT" => 422
    "PRECONDITION_REQUIRED" => 428
    "TOO_MANY_REQUESTS" => 429
    "CLIENT_CLOSED_REQUEST" => 499
    _ => 500
  }
}

///|
/// The failure a server answering in this protocol writes: the shape `getErrorShape` builds,
/// which is what a tRPC client reads to reconstruct its `TRPCClientError`.
pub fn failure_of(
  name : String,
  message : String,
  path~ : String = "",
  cause~ : Json = Json::null(),
) -> Failure {
  let code = failure_code(name)
  let status = failure_status(name)
  {
    code,
    name,
    http_status: status,
    message,
    path,
    data: {
      "code": Json::string(name),
      "httpStatus": Json::number(status.to_double()),
      "path": Json::string(path),
      "stack": Json::null(),
      "cause": cause,
    },
  }
}

///|
/// One item of a reply body.
fn outcome_json(outcome : Outcome) -> Json {
  match outcome {
    Ok(value) => { "result": { "data": value } }
    Failed(failure) =>
      {
        "error": {
          "message": Json::string(failure.message),
          "code": Json::number(failure.code.to_double()),
          "data": failure.data,
        },
      }
  }
}
