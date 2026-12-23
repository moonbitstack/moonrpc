// Typed handlers over the two pure engines: `unary`, `server_streaming`,
// `client_streaming`, `bidi`, and `bidi_each` backed by `moonproto/reflect`.

///|
fn word_desc() -> (@mpreflect.MessageDescriptor, @mpreflect.FieldDescriptor) {
  let field : @mpreflect.FieldDescriptor = {
    name: "text",
    full_name: "w.Word.text",
    number: 1,
    kind: @mpreflect.Kind::String,
    cardinality: @mpreflect.Cardinality::Optional,
    json_name: "text",
    text_name: "text",
    has_presence: false,
    is_extension: false,
    is_map: false,
    packed: false,
    oneof_index: None,
    message_type: None,
    enum_type: None,
    has_default: false,
    default_value: @mpreflect.Value::String(""),
    default_enum_name: None,
    containing_message: "w.Word",
    map_key_field: None,
    map_value_field: None,
  }
  let desc : @mpreflect.MessageDescriptor = {
    name: "Word",
    full_name: "w.Word",
    syntax: @mpreflect.Syntax::Proto3,
    fields: [field],
    oneofs: [],
    is_map_entry: false,
    reserved_names: [],
    reserved_ranges: [],
    required_numbers: [],
    extension_ranges: [],
    nested_messages: [],
    nested_enums: [],
    nested_extensions: [],
    file_path: "w.proto",
    map_key: None,
    map_value: None,
  }
  (desc, field)
}

///|
fn word_template() -> (@mpdyn.Message, @mpreflect.FieldDescriptor) {
  let (d, f) = word_desc()
  (@mpdyn.Message::new(d), f)
}

///|
fn word(text : String) -> Bytes {
  let (tpl, f) = word_template()
  let m = tpl.fresh()
  m.set(f, @mpreflect.Value::String(text))
  @mpproto.encode(m) catch {
    _ => b""
  }
}

///|
fn text_of(b : Bytes) -> String raise {
  let (tpl, f) = word_template()
  let m = tpl.fresh()
  @mpproto.decode(b[:], m)
  m.get(f).string()
}

///|
fn call(handler : @stream.Handler, body : Bytes) -> @client.CallReply raise {
  let server = @server.H2Server::new()
  mount(server, "/w.W/M", handler)
  let client = @client.H2Client::new()
  let (id, frames) = client.unary("/w.W/M", body)
  drive_pair(server, client, id, frames)
  client.reply(id)
}

///|
fn[R : @stream.Registrar] mount(
  registrar : R,
  path : String,
  handler : @stream.Handler,
) -> Unit {
  registrar.register_handler(path, handler)
}

///|
test "unary decodes the request and encodes the reply" {
  let (tpl, f) = word_template()
  let reply = call(
    @service.unary(tpl, (_ctx, w) => {
      let out = tpl.fresh()
      out.set(f, @mpreflect.Value::String(w.get(f).string().to_upper()))
      out
    }),
    word("hi"),
  )
  assert_eq(reply.grpc_status, 0)
  assert_eq(text_of(reply.messages[0]), "HI")
}

///|
test "a StatusError is answered with its status, anything else with UNKNOWN" {
  let (tpl, f) = word_template()
  let reply = call(
    @service.unary(tpl, fn(_ctx, w) -> @mpdyn.Message raise {
      raise @wire.StatusError(NotFound, "no word \{w.get(f).string()}")
    }),
    word("x"),
  )
  assert_eq((reply.grpc_status, reply.grpc_message), (5, "no word x"))
  let reply = call(
    @service.unary(tpl, fn(_ctx, _w) -> @mpdyn.Message raise { fail("broke") }),
    word("x"),
  )
  assert_eq(reply.grpc_status, 2)
  assert_true(reply.grpc_message.contains("broke"))
  assert_eq(reply.messages.length(), 0)
}

///|
test "a request that does not decode is INTERNAL and never reaches the handler" {
  let (tpl, _) = word_template()
  let mut reached = false
  let reply = call(
    @service.unary(tpl, (_ctx, w) => {
      reached = true
      w
    }),
    b"\x0a\x05ab",
  )
  assert_eq(reply.grpc_status, 13)
  assert_true(
    reply.grpc_message.has_prefix("grpc: error unmarshalling request"),
  )
  assert_false(reached)
}

///|
test "server_streaming encodes each reply in turn" {
  let (tpl, f) = word_template()
  let server = @server.H2Server::new()
  mount(
    server,
    "/w.W/Up",
    @service.server_streaming(tpl, (_ctx, w) => {
      let s = w.get(f).string()
      let a = tpl.fresh()
      a.set(f, @mpreflect.Value::String(s + "1"))
      let b = tpl.fresh()
      b.set(f, @mpreflect.Value::String(s + "2"))
      [a, b]
    }),
  )
  let client = @client.H2Client::new()
  let id = client.open("/w.W/Up")
  let frames = client.send(id, word("n"), end=true)
  drive_pair(server, client, id, frames)
  let reply = client.reply(id)
  assert_eq(reply.grpc_status, 0)
  assert_eq(reply.messages.map(text_of), ["n1", "n2"])
}

///|
test "client_streaming decodes every request for one reply" {
  let (tpl, f) = word_template()
  let server = @server.H2Server::new()
  mount(
    server,
    "/w.W/Join",
    @service.client_streaming(tpl, (_ctx, ws) => {
      let out = tpl.fresh()
      out.set(
        f,
        @mpreflect.Value::String(ws.map(w => w.get(f).string()).join("+")),
      )
      out
    }),
  )
  let client = @client.H2Client::new()
  let id = client.open("/w.W/Join")
  let all : Array[@http2.Frame] = []
  for t in ["a", "b", "c"] {
    all.append(client.send(id, word(t)))
  }
  all.append(client.close_send(id))
  drive_pair(server, client, id, all)
  let reply = client.reply(id)
  assert_eq(reply.grpc_status, 0)
  assert_eq(text_of(reply.messages[0]), "a+b+c")
}

///|
fn settle(
  server : @server.H2Server,
  client : @client.H2Client,
  to_server : Array[@http2.Frame],
  to_client : Array[@http2.Frame],
) -> Unit raise {
  let mut si = 0
  let mut ci = 0
  while si < to_server.length() || ci < to_client.length() {
    if si < to_server.length() {
      to_client.append(server.feed(to_server[si]))
      si += 1
    } else {
      to_server.append(client.feed(to_client[ci]))
      ci += 1
    }
  }
}

///|
test "bidi answers once the client half-closes" {
  let (tpl, _) = word_template()
  let server = @server.H2Server::new()
  mount(server, "/w.W/Back", @service.bidi(tpl, (_ctx, ws) => ws.rev()))
  let client = @client.H2Client::new()
  let id = client.open("/w.W/Back")
  let all : Array[@http2.Frame] = []
  for t in ["a", "b", "c"] {
    all.append(client.send(id, word(t)))
  }
  all.append(client.close_send(id))
  drive_pair(server, client, id, all)
  let reply = client.reply(id)
  assert_eq(reply.grpc_status, 0)
  assert_eq(reply.messages.map(text_of), ["c", "b", "a"])
}

///|
test "bidi_each answers each request as it arrives, then at the end" {
  let (tpl, f) = word_template()
  let server = @server.H2Server::new()
  mount(
    server,
    "/w.W/Echo",
    @service.bidi_each(
      tpl,
      (_ctx, w) => {
        let out = tpl.fresh()
        out.set(f, @mpreflect.Value::String(w.get(f).string().to_upper()))
        [out]
      },
      end=_ctx => {
        let bye = tpl.fresh()
        bye.set(f, @mpreflect.Value::String("bye"))
        [bye]
      },
    ),
  )
  let client = @client.H2Client::new()
  let id = client.open("/w.W/Echo")
  settle(
    server,
    client,
    client.preface() + client.send(id, word("hi")),
    server.preface(),
  )
  assert_false(client.is_done(id))
  assert_eq(client.take_messages(id).map(text_of), ["HI"])
  settle(server, client, client.close_send(id), [])
  assert_true(client.is_done(id))
  let reply = client.reply(id)
  assert_eq(reply.grpc_status, 0)
  assert_eq(reply.messages.map(text_of), ["bye"])
}

///|
test "bidi_each answers an error with its status and stops answering" {
  let (tpl, f) = word_template()
  let server = @server.H2Server::new()
  let seen = []
  mount(
    server,
    "/w.W/Fail",
    @service.bidi_each(tpl, fn(_ctx, w) -> Array[@mpdyn.Message] raise {
      let s = w.get(f).string()
      seen.push(s)
      raise @wire.StatusError(InvalidArgument, "no \{s}")
    }),
  )
  let client = @client.H2Client::new()
  let id = client.open("/w.W/Fail")
  let all = client.send(id, word("x"))
  all.append(client.close_send(id))
  drive_pair(server, client, id, all)
  let reply = client.reply(id)
  assert_eq(reply.grpc_status, @wire.Status::InvalidArgument.code())
  assert_eq(reply.grpc_message, "no x")
  assert_eq(seen, ["x"])
}

///|
test "bidi never reaches the handler when a request does not decode" {
  let (tpl, _) = word_template()
  let server = @server.H2Server::new()
  let mut reached = false
  mount(
    server,
    "/w.W/Back",
    @service.bidi(tpl, (_ctx, ws) => {
      reached = true
      ws
    }),
  )
  let client = @client.H2Client::new()
  let id = client.open("/w.W/Back")
  let all = client.send(id, b"\xff")
  all.append(client.close_send(id))
  drive_pair(server, client, id, all)
  assert_eq(client.reply(id).grpc_status, @wire.Status::Internal.code())
  assert_false(reached)
}

///|
fn reply_of(grpc_status : Int32, messages : Array[Bytes]) -> @client.CallReply {
  {
    status: b"200",
    grpc_status,
    grpc_message: "why",
    headers: [],
    messages,
    trailers: [],
    committed: true,
    unprocessed: false,
  }
}

///|
fn status_raised(f : () -> Unit raise) -> (@wire.Status, String)? {
  try {
    f()
    None
  } catch {
    @wire.StatusError(s, m) => Some((s, m))
    _ => None
  }
}

///|
test "CallReply::ok gives the messages of an OK call and raises any other status" {
  assert_eq(reply_of(0, [b"a", b"b"]).ok(), [b"a", b"b"])
  assert_eq(
    status_raised(() => ignore(reply_of(5, []).ok())),
    Some((NotFound, "why")),
  )
  assert_eq(
    status_raised(() => ignore(reply_of(-1, []).ok())),
    Some((Internal, "server closed the stream without sending trailers")),
  )
  assert_eq(
    status_raised(() => ignore(reply_of(99, []).ok())),
    Some((Unknown, "why")),
  )
}

///|
test "CallReply::one wants exactly one message" {
  assert_eq(reply_of(0, [b"a"]).one(), b"a")
  assert_eq(
    status_raised(() => ignore(reply_of(0, []).one())).map(p => p.0),
    Some(Internal),
  )
  assert_eq(
    status_raised(() => ignore(reply_of(0, [b"a", b"b"]).one())).map(p => p.0),
    Some(Internal),
  )
  assert_eq(
    status_raised(() => ignore(reply_of(14, [b"a"]).one())).map(p => p.0),
    Some(Unavailable),
  )
}
