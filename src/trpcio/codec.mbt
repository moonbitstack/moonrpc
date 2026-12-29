///|
/// The body of a reply: one item alone, or an array of them for a batch.
pub fn encode_reply(outcomes : Array[Outcome], batch~ : Bool) -> String {
  if batch {
    return @moonjson.dumps(Json::array(outcomes.map(outcome_json)))
  }
  match outcomes {
    [one] => @moonjson.dumps(outcome_json(one))
    [] => @moonjson.dumps(Json::null())
    _ =>
      // More than one answer to a call that was not a batch: answer them all rather than
      // drop one, and let the caller see the shape it asked for.
      @moonjson.dumps(Json::array(outcomes.map(outcome_json)))
  }
}

///|
/// A failure read back from the wire.
fn failure_from_json(value : Json) -> Failure {
  let message = match value {
    Object(members) =>
      match members.get("message") {
        Some(String(text)) => text
        _ => ""
      }
    _ => ""
  }
  let code = match value {
    Object(members) =>
      match members.get("code") {
        Some(Number(number, ..)) => number.to_int()
        _ => -32603
      }
    _ => -32603
  }
  let data = match value {
    Object(members) =>
      match members.get("data") {
        Some(inner) => inner
        None => Json::null()
      }
    _ => Json::null()
  }
  let name = match data {
    Object(members) =>
      match members.get("code") {
        Some(String(text)) => text
        _ => failure_name(code)
      }
    _ => failure_name(code)
  }
  let http_status = match data {
    Object(members) =>
      match members.get("httpStatus") {
        Some(Number(number, ..)) => number.to_int()
        _ => failure_status(name)
      }
    _ => failure_status(name)
  }
  let path = match data {
    Object(members) =>
      match members.get("path") {
        Some(String(text)) => text
        _ => ""
      }
    _ => ""
  }
  { code, name, http_status, message, path, data, }
}

///|
/// One item of a reply read back.
fn outcome_of_json(value : Json) -> Outcome {
  match value {
    Object(members) =>
      match members.get("error") {
        Some(error) => Failed(failure_from_json(error))
        None =>
          match members.get("result") {
            Some(Object(result)) =>
              match result.get("data") {
                Some(data) => Ok(data)
                None => Ok(Json::null())
              }
            _ => Ok(Json::null())
          }
      }
    _ => Failed(failure_of("BAD_REQUEST", "the reply was not an object"))
  }
}

///|
/// Read a reply body. `batch` says whether an array is the shape the caller asked for; a
/// server that answers a single call with an array is still understood, because that is what
/// a batch of one looks like. What the shape cannot excuse is the count: one call has one
/// answer, and two is not it.
pub fn decode_reply(body : String, batch~ : Bool) -> Array[Outcome]? {
  let value = @moonjson.loads(body, flavor=@moonjson.strict) catch {
    _ => return None
  }
  // A batch answered with one object is a batch of one, and a single call answered with an
  // array is the same thing read the other way, so the shape does not decide the meaning.
  match value {
    Array(items) =>
      if !batch && items.length() > 1 {
        None
      } else {
        Some(items.map(outcome_of_json))
      }
    _ => Some([outcome_of_json(value)])
  }
}

///|
/// The inputs a request body carries. A single call sends its input bare; a batch sends an
/// object keyed by position, and a call with no input is absent rather than null.
pub fn decode_inputs(body : String, batch~ : Bool) -> Array[Json?]? {
  if body.length() == 0 {
    return Some(if batch { [] } else { [None] })
  }
  let value = @moonjson.loads(body, flavor=@moonjson.strict) catch {
    _ => return None
  }
  if !batch {
    return Some([Some(value)])
  }
  match value {
    Object(members) => {
      let count = members.length()
      let out : Array[Json?] = []
      for index = 0; index < count; index = index + 1 {
        match members.get(index.to_string()) {
          Some(item) => out.push(Some(item))
          None => out.push(None)
        }
      }
      Some(out)
    }
    _ => None
  }
}

///|
/// The path list a batch request names: `a.b,c.d`.
pub fn decode_paths(path : String) -> Array[String] {
  let out : Array[String] = []
  for part in path.split(",") {
    let trimmed = part.trim(chars=" ").to_owned()
    if trimmed.length() > 0 {
      out.push(trimmed)
    }
  }
  out
}

///|
/// The request a client makes of this protocol: whether it is a batch, which procedures it
/// names, and what body to send.
pub(all) struct Request {
  // The path as it goes on the wire: one procedure, or a comma-separated list for a batch.
  target : String
  batch : Bool
  body : String
  // Whether the call may be made with GET, which is what tRPC's httpLink does for a query.
  get : Bool
}

///|
/// The request one call is made with. A query goes out as a GET, with its input in the query
/// string when it has one, as tRPC's httpLink does; anything else is a POST. The verb is what
/// the kind decides — a query with no input is still a GET, and still names no `input`.
pub fn request_of(call : Call, get~ : Bool = false) -> Request {
  let body = single_body(call)
  if get {
    {
      target: if body.length() > 0 {
        call.path + "?input=" + percent_encode(body)
      } else {
        call.path
      },
      batch: false,
      body: "",
      get: true,
    }
  } else {
    { target: call.path, batch: false, body, get: false, }
  }
}

///|
/// The request a batch of calls is made with.
pub fn batch_request_of(calls : Array[Call], get~ : Bool = false) -> Request {
  let body = batch_body(calls)
  let paths = paths_of(calls)
  if get && body.length() > 0 {
    {
      target: paths + "?batch=1&input=" + percent_encode(body),
      batch: true,
      body: "",
      get: true,
    }
  } else {
    { target: paths + "?batch=1", batch: true, body, get: false, }
  }
}

///|
/// Percent-encode what a query parameter cannot carry literally. tRPC's own client uses
/// `encodeURIComponent`, which leaves `A-Za-z0-9-_.!~*'()` alone and escapes the rest.
pub fn percent_encode(text : String) -> String {
  @moonurl.escape_text(text[:], kind=@moonurl.Bare, spare="-_.!~*'()")
}

///|
/// Percent-decode a query parameter.
pub fn percent_decode(text : String) -> String {
  @moonurl.unescape_text(text.replace_all(old="+", new="%20")[:])
}
