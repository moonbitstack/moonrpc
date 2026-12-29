///|
impl @mpreflect.MessageType for GreetType with fn zero(_self) {
  Greet::new() as &@mpreflect.Message
}

///|
impl @mpreflect.MessageType for GreetType with fn descriptor(_self) {
  greet_desc
}

///|
impl @mpreflect.Message for Greet with fn descriptor(_self) {
  greet_desc
}

///|
impl @mpreflect.Message for Greet with fn message_type(_self) {
  GreetType::{ marker: (), } as &@mpreflect.MessageType
}

///|
impl @mpreflect.Message for Greet with fn is_valid(_self) {
  true
}

///|
impl @mpreflect.Message for Greet with fn range(self, visit) {
  for field in greet_desc.fields {
    if @mpreflect.Message::has(self, field) &&
      !visit(field, @mpreflect.Message::get(self, field)) {
      return
    }
  }
}

///|
impl @mpreflect.Message for Greet with fn range_extensions(_self, _visit) {
  ()
}

///|
impl @mpreflect.Message for Greet with fn has(self, field) {
  field.number == 1 && self.text.length() > 0
}

///|
impl @mpreflect.Message for Greet with fn clear(self, field) {
  if field.number == 1 {
    self.text = ""
  }
}

///|
impl @mpreflect.Message for Greet with fn get(self, field) {
  if field.number == 1 {
    @mpreflect.String(self.text)
  } else {
    @mpreflect.invalid
  }
}

///|
impl @mpreflect.Message for Greet with fn set(self, field, value) {
  if field.number == 1 {
    self.text = value.string()
  }
}

///|
impl @mpreflect.Message for Greet with fn mutable(self, field) {
  @mpreflect.Message::get(self, field)
}

///|
impl @mpreflect.Message for Greet with fn new_field(_self, field) {
  @mpreflect.new_field_value(field)
}

///|
impl @mpreflect.Message for Greet with fn which_oneof(_self, _oneof) {
  None
}

///|
impl @mpreflect.Message for Greet with fn get_unknown(_self) {
  @mpreflect.RawFields::from_bytes(b"")
}

///|
impl @mpreflect.Message for Greet with fn set_unknown(_self, _raw) {
  ()
}

///|
impl @mpreflect.Fresh for Greet with fn fresh(_self) {
  Greet::new()
}

///|
fn hello_req(name : String) -> Bytes {
  let w = @pb.Writer::new()
  w.string_(1, name)
  w.to_bytes()
}

///|
fn read_field1(msg : Bytes) -> String {
  let r = @pb.Reader::new(msg)
  try {
    let _ = r.read_tag()
    r.read_string()
  } catch {
    _ => ""
  }
}

///|
fn fail_handler(_ctx : @moonrpc.RpcContext, _req : Greet) -> Greet raise {
  raise @wire.StatusError(@wire.Status::NotFound, "no such word")
}

///|
fn frame_info(f : @http2.Frame) -> (Int32, Bool) {
  match f {
    @http2.Headers(stream_id~, end_stream~, ..) => (stream_id, end_stream)
    @http2.Data(stream_id~, end_stream~, ..) => (stream_id, end_stream)
    @http2.Priority(stream_id~, ..) => (stream_id, false)
    @http2.RstStream(stream_id~, ..) => (stream_id, false)
    @http2.PushPromise(stream_id~, ..) => (stream_id, false)
    @http2.WindowUpdate(stream_id~, ..) => (stream_id, false)
    @http2.Continuation(stream_id~, ..) => (stream_id, false)
    _ => (0, false)
  }
}

///|
fn frame_json(f : @http2.Frame, dir : String) -> String {
  let (sid, es) = frame_info(f)
  "{\"d\":\"" +
  dir +
  "\",\"c\":" +
  f.code().to_string() +
  ",\"s\":" +
  sid.to_string() +
  ",\"es\":" +
  (if es { "true" } else { "false" }) +
  ",\"h\":\"" +
  to_hex(f.encode()) +
  "\"}"
}

///|
/// Drive a call of the given `kind` through the two pure engines in memory and
/// return the full, time-ordered frame list (HEADERS, DATA, trailing grpc-status
/// trailers) as JSON. `kind` is one of `unary`, `server`, `client`, `bidi`, `error`.
pub fn demo_run(kind : String) -> String {
  let server = @moonrpc.H2Server::new()
  server.register("/demo.Greeter/SayHello", req => {
    let w = @pb.Writer::new()
    w.string_(1, "hello, " + read_field1(req))
    w.to_bytes()
  })
  server.register_handler(
    "/demo.Greeter/Fail",
    @moonrpc.unary(Greet::new(), fail_handler),
  )
  server.register_server_streaming("/demo.Counter/Up", (_ctx, _req) => {
    [b"1", b"2", b"3"]
  })
  server.register_client_streaming("/demo.Sum/Add", (_ctx, msgs) => {
    let buf = Buffer()
    buf.write_bytesview(b"got")
    for m in msgs {
      buf.write_byte(b'/')
      buf.write_bytesview(m)
    }
    buf.to_bytes()
  })
  server.register_bidi("/demo.Chat/Talk", _ctx => @moonrpc.BidiHandler::{
    on_message: fn(m : Bytes) -> Array[Bytes] { [m + b"!"] },
    on_end: fn() -> Array[Bytes] { [] },
  })
  let client = @moonrpc.H2Client::new()
  let to_server : Array[@http2.Frame] = []
  let to_client : Array[@http2.Frame] = []
  let fj : Array[String] = []
  for f in client.preface() {
    to_server.push(f)
    fj.push(frame_json(f, "C"))
  }
  for f in server.preface() {
    to_client.push(f)
    fj.push(frame_json(f, "S"))
  }
  let mut id = 0
  if kind == "server" {
    id = client.open("/demo.Counter/Up")
    for f in client.send(id, b"go", end=true) {
      to_server.push(f)
      fj.push(frame_json(f, "C"))
    }
  } else if kind == "client" {
    id = client.open("/demo.Sum/Add")
    for f in client.send(id, b"a") {
      to_server.push(f)
      fj.push(frame_json(f, "C"))
    }
    for f in client.send(id, b"b") {
      to_server.push(f)
      fj.push(frame_json(f, "C"))
    }
    for f in client.close_send(id) {
      to_server.push(f)
      fj.push(frame_json(f, "C"))
    }
  } else if kind == "bidi" {
    id = client.open("/demo.Chat/Talk")
    for f in client.send(id, b"hi") {
      to_server.push(f)
      fj.push(frame_json(f, "C"))
    }
    for f in client.send(id, b"yo") {
      to_server.push(f)
      fj.push(frame_json(f, "C"))
    }
    for f in client.close_send(id) {
      to_server.push(f)
      fj.push(frame_json(f, "C"))
    }
  } else {
    let path = if kind == "error" {
      "/demo.Greeter/Fail"
    } else {
      "/demo.Greeter/SayHello"
    }
    let (i, frames) = client.unary(path, hello_req("world"))
    id = i
    for f in frames {
      to_server.push(f)
      fj.push(frame_json(f, "C"))
    }
  }
  let mut si = 0
  let mut ci = 0
  let mut steps = 0
  while !client.is_done(id) && steps < 100000 {
    steps = steps + 1
    if si < to_server.length() {
      let f = to_server[si]
      si = si + 1
      for r in server.feed(f) {
        to_client.push(r)
        fj.push(frame_json(r, "S"))
      }
    } else if ci < to_client.length() {
      let f = to_client[ci]
      ci = ci + 1
      try {
        for r in client.feed(f) {
          to_server.push(r)
          fj.push(frame_json(r, "C"))
        }
      } catch {
        _ => ()
      }
    } else {
      break
    }
  }
  let reply = client.reply(id)
  let rb : StringBuilder = StringBuilder()
  rb.write_string("[")
  for i = 0; i < reply.messages.length(); i = i + 1 {
    if i > 0 {
      rb.write_string(",")
    }
    rb.write_string("\"" + json_escape(ascii(reply.messages[i])) + "\"")
  }
  rb.write_string("]")
  "{\"kind\":\"" +
  kind +
  "\",\"frames\":[" +
  fj.join(",") +
  "],\"grpc_status\":" +
  reply.grpc_status.to_string() +
  ",\"grpc_message\":\"" +
  json_escape(reply.grpc_message) +
  "\",\"replies\":" +
  rb.to_string() +
  "}"
}

// -- browser bootstrap -------------------------------------------------------
// The executable form is JS-only (`supported_targets = "js"` in moon.pkg), so the
// `extern "js"` bridge below is never compiled for the native/wasm backends and the
// workspace-wide `--target all` gate stays green. On load, `main` exposes the two
// public demo functions on `globalThis` so the documentation showcase can call the
// real, shipped library from the page.

///|
extern "js" fn js_set_global(name : String, f : (String) -> String) = "(name, f) => { globalThis[name] = f; }"

///|
#coverage.skip
fn main {
  js_set_global("moonrpcEncodeMessage", demo_encode_message)
  js_set_global("moonrpcRun", demo_run)
  ignore(demo_encode_message("alice|3|deadbeef|"))
  ignore(demo_run("unary"))
}
