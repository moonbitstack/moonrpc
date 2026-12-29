///|
async test "unary gRPC call served over the self-built h2c transport" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register("/echo.Echo/Say", req => b"echo:" + req)
    let port_18071 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    let (status, grpc_status, reply) = unary_call(
      "127.0.0.1", port_18071, b"/echo.Echo/Say", b"world",
    )
    assert_eq(status == b"200", true)
    assert_eq(grpc_status == b"0", true)
    assert_eq(reply == b"echo:world", true)
    task.cancel()
  })
}

///|
async test "an unregistered method is served UNIMPLEMENTED over h2c" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register("/echo.Echo/Say", req => req)
    let port_18072 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    let (_status, grpc_status, _reply) = unary_call(
      "127.0.0.1", port_18072, b"/echo.Echo/Missing", b"x",
    )
    assert_eq(grpc_status == b"12", true)
    task.cancel()
  })
}

///|
/// A streaming in-process h2c gRPC client: it opens one stream, sends every
/// message in `requests` as its own length-prefixed DATA (the last carrying
/// END_STREAM, or END_STREAM on the HEADERS when there are none), then reads the
/// whole response, reassembling the reply messages in order and returning
/// `(:status, grpc-status, [reply messages])`. Drives both server- and
/// client-streaming (and the bidi collect-all case).
async fn streaming_call(
  host : String,
  port : Int32,
  path : Bytes,
  requests : Array[Bytes],
) -> (Bytes, Bytes, Array[Bytes]) {
  let conn = @socket.Tcp::connect(
    @socket.Addr::parse(host + ":" + port.to_string()),
  )
  conn.write(@http2.preface)
  conn.write(@http2.Frame::Settings(params=[], ack=false).encode())
  let enc = @hpack.Encoder::new()
  let block = enc.encode([
    { name: b":method", value: b"POST", },
    { name: b":scheme", value: b"http", },
    { name: b":path", value: path, },
    { name: b":authority", value: b"127.0.0.1", },
    { name: b"content-type", value: b"application/grpc", },
    { name: b"te", value: b"trailers", },
  ])
  let n = requests.length()
  conn.write(
    @http2.Frame::Headers(
      stream_id=1,
      fragment=block,
      end_stream=n == 0,
      end_headers=true,
      priority=None,
      padding=0,
    ).encode(),
  )
  for i = 0; i < n; i = i + 1 {
    conn.write(
      @http2.Frame::Data(
        stream_id=1,
        data=@moonrpc.encode_message(requests[i]),
        end_stream=i == n - 1,
        padding=0,
      ).encode(),
    )
  }
  let dec = @hpack.Decoder::new()
  let acc = @buffer.Buffer()
  let mut status = b""
  let mut grpc_status = b""
  let mut done = false
  while !done {
    let frame = read_frame(conn)
    match frame {
      Settings(ack~, ..) =>
        if !ack {
          conn.write(@http2.Frame::Settings(params=[], ack=true).encode())
        }
      Headers(fragment~, end_stream~, ..) => {
        for h in dec.decode(fragment) {
          if h.name == b":status" {
            status = h.value
          }
          if h.name == b"grpc-status" {
            grpc_status = h.value
          }
        }
        if end_stream {
          done = true
        }
      }
      Data(data~, ..) => acc.write_bytesview(data[:])
      _ => ()
    }
  }
  conn.close()
  (status, grpc_status, @moonrpc.split_messages(acc.to_bytes()))
}

///|
async test "server-streaming: a real h2c call receives multiple framed replies in order" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register_server_streaming("/count.C/Up", (_ctx, req) => {
      [req + b"-1", req + b"-2", req + b"-3"]
    })
    let port_18073 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    let (status, grpc_status, replies) = streaming_call(
      "127.0.0.1",
      port_18073,
      b"/count.C/Up",
      [b"n"],
    )
    assert_eq(status == b"200", true)
    assert_eq(grpc_status == b"0", true)
    assert_eq(replies.length(), 3)
    assert_eq(replies[0] == b"n-1", true)
    assert_eq(replies[1] == b"n-2", true)
    assert_eq(replies[2] == b"n-3", true)
    task.cancel()
  })
}

///|
async test "client-streaming: a real h2c call sends many messages and gets one reply" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register_client_streaming("/sum.S/Add", (_ctx, msgs) => {
      let buf = @buffer.Buffer()
      buf.write_bytesview(b"got"[:])
      for m in msgs {
        buf.write_byte(b'/')
        buf.write_bytesview(m[:])
      }
      buf.to_bytes()
    })
    let port_18074 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    let (status, grpc_status, replies) = streaming_call(
      "127.0.0.1",
      port_18074,
      b"/sum.S/Add",
      [b"a", b"b", b"c"],
    )
    assert_eq(status == b"200", true)
    assert_eq(grpc_status == b"0", true)
    assert_eq(replies.length(), 1)
    assert_eq(replies[0] == b"got/a/b/c", true)
    task.cancel()
  })
}

///|
async test "bidi-streaming: a real h2c call echoes each message and closes with a farewell" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register_bidi("/chat.C/Echo", _ctx => @moonrpc.BidiHandler::{
      on_message: m => [b"re:" + m],
      on_end: () => [b"bye"],
    })
    let port_18075 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    let (status, grpc_status, replies) = streaming_call(
      "127.0.0.1",
      port_18075,
      b"/chat.C/Echo",
      [b"one", b"two"],
    )
    assert_eq(status == b"200", true)
    assert_eq(grpc_status == b"0", true)
    // an echo per request, then the farewell from on_end.
    assert_eq(replies.length(), 3)
    assert_eq(replies[0] == b"re:one", true)
    assert_eq(replies[1] == b"re:two", true)
    assert_eq(replies[2] == b"bye", true)
    task.cancel()
  })
}

///|
/// The descriptor of a `greet.Greeter` service, registered with reflection so the
/// in-process client below can discover it over the wire.
fn greet_descriptor() -> @mpreflect.FileDescriptor raise @mpdesc.Refused {
  @mpdesc.build_file({
    name: "greet.proto",
    package_name: "greet",
    syntax: "proto3",
    message_type: [
      {
        name: "HelloRequest",
        field: [
          {
            name: "name",
            number: 1,
            label: 1,
            type_code: 9,
            type_name: None,
            json_name: None,
            default_value: None,
            oneof_index: None,
            proto3_optional: false,
            packed_off: false,
            extendee: None,
            features: @mpdesc.features_auto,
            options: [],
          },
        ],
        nested_type: [],
        enum_type: [],
        extension: [],
        oneof_decl: [],
        reserved_range: [],
        reserved_name: [],
        extension_range: [],
        map_entry: false,
        features: @mpdesc.features_auto,
        options: [],
      },
    ],
    enum_type: [],
    service: [
      {
        name: "Greeter",
        methods: [
          {
            name: "SayHello",
            input_type: ".greet.HelloRequest",
            output_type: ".greet.HelloReply",
            client_streaming: false,
            server_streaming: false,
          },
        ],
      },
    ],
    extension: [],
    dependency: [],
    public_dependency: [],
    edition: None,
    features: @mpdesc.features_auto,
    options: [],
  })
}

///|
/// The end-to-end reflection milestone: a real bidi `ServerReflectionInfo` call
/// over the self-built h2c transport. An in-process reflection client lists the
/// server's services and describes one, receiving the real FileDescriptorProto
/// bytes back over the socket — exactly what `grpcurl list` / `describe` drive.
/// The mutation guard corrupts the transported descriptor and confirms the decode
/// then fails, so the assertions are load-bearing.
async test "reflection: a real h2c bidi call lists and describes a registered service" {
  @async.with_task_group(g => {
    let server = GrpcServer::new()
    server.register("/greet.Greeter/SayHello", req => req)
    let refl = @moonrpc.ReflectionService::new()
    refl.add_file(greet_descriptor())
    server.register_reflection(refl)
    let port_18076 = server.bind(port=0).port()
    let task = g.spawn(() => server.serve())
    @async.sleep(300)
    let refl_path = b"/grpc.reflection.v1.ServerReflection/ServerReflectionInfo"

    // ListServices over the wire.
    let (ls, ls_status, list_replies) = streaming_call(
      "127.0.0.1",
      port_18076,
      refl_path,
      [@moonrpc.encode_reflection_request(ListServices("*"))],
    )
    assert_eq(ls == b"200", true)
    assert_eq(ls_status == b"0", true)
    assert_eq(list_replies.length(), 1)
    match @moonrpc.decode_reflection_response(list_replies[0]) {
      ServiceList(names) => assert_eq(names.contains("greet.Greeter"), true)
      _ => abort("reflection ListServices did not return a service list")
    }

    // FileContainingSymbol over the wire -> a real FileDescriptorProto.
    let (_fs, fs_status, desc_replies) = streaming_call(
      "127.0.0.1",
      port_18076,
      refl_path,
      [
        @moonrpc.encode_reflection_request(
          FileContainingSymbol("greet.Greeter"),
        ),
      ],
    )
    assert_eq(fs_status == b"0", true)
    let protos = match @moonrpc.decode_reflection_response(desc_replies[0]) {
      FileDescriptors(p) => p
      _ => abort("reflection FileContainingSymbol did not return descriptors")
    }
    assert_eq(protos.length(), 1)
    let described = @mpdesc.build_file(@mpdesc.decode_file_proto(protos[0][:]))
    assert_eq(described.services[0].name == "Greeter", true)
    assert_eq(described.path == "greet.proto", true)

    // MUTATION: corrupt a varint (the first field's length prefix) in the exact
    // bytes that came back over the socket -> the decode that just succeeded fails.
    let arr = protos[0].to_array()
    arr[1] = (0x7F).to_byte()
    let broke = try {
      let _ = @mpdesc.build_file(
        @mpdesc.decode_file_proto(Bytes::from_array(arr)[:]),
      )
      false
    } catch {
      _ => true
    }
    assert_eq(broke, true)
    task.cancel()
  })
}
