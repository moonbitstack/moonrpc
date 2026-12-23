///|
fn same(what : String, left : String, right : String) -> Unit {
  if left != right {
    abort(
      "\{what} differs\n--- the .proto ---\n\{left}\n--- the declarations ---\n\{right}",
    )
  }
}

///|
fn call(path : String, request : Bytes) -> @moonrpc.CallReply raise {
  let server = @moonrpc.H2Server::new()
  Greeter::{ greeting: "hello", }.register(server)
  let client = @moonrpc.H2Client::new()
  let id = client.open(path)
  let to_server : Array[@http2.Frame] = [..client.preface()]
  to_server.append(client.send(id, request))
  to_server.append(client.close_send(id))
  let to_client : Array[@http2.Frame] = [..server.preface()]
  let mut si = 0
  let mut ci = 0
  while !client.is_done(id) {
    if si < to_server.length() {
      to_client.append(server.feed(to_server[si]))
      si += 1
    } else if ci < to_client.length() {
      to_server.append(client.feed(to_client[ci]))
      ci += 1
    } else {
      break
    }
  }
  client.reply(id)
}

///|
#coverage.skip
fn main raise {
  let (name, text) = proto_source()
  let from_proto = @parser.compile_files([(name, text)])[0]
  let from_declarations = descriptor()
  println(
    "compiled      \{from_proto.path}  package \{from_proto.package_name}  \{from_proto.symbols().length()} symbols",
  )
  println(
    "declared      \{from_declarations.path}  package \{from_declarations.package_name}  \{from_declarations.symbols().length()} symbols",
  )
  same(
    "the descriptor",
    @desc.file_source(from_proto),
    @desc.file_source(from_declarations),
  )
  println("the two describe the same file")
  println("")

  let request : HelloRequest = {
    name: "Leo",
    tags: ["a", "bcd"],
    nickname: Some("Leo"),
    mood: Grumpy,
    extras: { "calls": 42L, "zero": 0L },
    badge: { label: "chief", },
  }
  let schema = @connect.Schema::of([from_proto])
  let bytes = @proto.encode(request)
  let json = schema.to_json(".greet.v1.HelloRequest", bytes)
  println("generated     \{@base16.encode(bytes)}")
  println("protobuf JSON \{@moonjson.dumps(json)}")
  let written = schema.to_bytes(".greet.v1.HelloRequest", json)
  println("via .proto    \{@base16.encode(written)}")
  same("the octets", @base16.encode(written), @base16.encode(bytes))
  println("the two write the same octets, field by field")
  println("")

  let reply = call("/greet.v1.Greeter/SayHello", bytes)
  let back = HelloReply::new()
  @proto.decode(reply.messages[0][:], back)
  println(
    "SayHello      \{@moonrpc.Status::of(reply.grpc_status).name()}  \{@base16.encode(reply.messages[0])}",
  )
  println(
    "              \"\{back.message}\", \{back.call_count} call(s), \{back.scores.length()} score(s), \{back.badges[0].label}",
  )
  println(
    "              \{@moonjson.dumps(schema.to_json(".greet.v1.HelloReply", reply.messages[0]))}",
  )
}
