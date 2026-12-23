///|
#proto.enum
pub enum Mood {
  Calm = 0
  Glad = 1
}

///|
#proto.message
pub struct HelloRequest {
  mut name : String
  mut mood : Mood
  extras : Map[String, Int64]
}

///|
#proto.message
pub struct HelloReply {
  mut message : String
  mut mood : Mood
  mut total : Int64
  echo_headers : Array[String]
  mut deadline_ms : Int64
}

///|
#proto.message
pub struct Upto {
  mut n : Int32
}

///|
#proto.message
pub struct Number {
  mut value : Int32
}

///|
/// A message big enough to need more than one HTTP/2 frame in each direction.
#proto.message
pub struct Batch {
  values : Array[Int32]
}

///|
/// The greeter grpcurl lists, describes and calls through Server Reflection,
/// one method of each cardinality.
#rpc.service(name="greet.Greeter")
pub struct Greeter {}

///|
/// The `google.protobuf.Any` a rich error carries: a `google.protobuf.StringValue` holding
/// `text`, which is a message every gRPC client's runtime already knows.
fn string_value_any(text : String) -> Bytes {
  let inner = @protobuf.StringValue::new()
  inner.set_value(text)
  let any = @protobuf.Any::new()
  any.set_type_url("type.googleapis.com/google.protobuf.StringValue")
  any.set_value(@proto.encode(inner) catch { _ => b"" })
  @proto.encode(any) catch {
    _ => b""
  }
}

///|
#rpc.method
fn Greeter::say_hello(
  self : Greeter,
  ctx : @moonrpc.RpcContext,
  req : HelloRequest,
) -> HelloReply raise {
  ignore(self)
  if req.name == "" {
    ctx.add_error_detail(string_value_any("name is required"))
    raise @wire.StatusError(InvalidArgument, "name is required")
  }
  let echoed : Array[String] = []
  for h in ctx.metadata {
    let name = @utf8.decode_lossy(h.name)
    if name.has_prefix("x-test-") {
      echoed.push(name + "=" + @utf8.decode_lossy(h.value))
    }
  }
  {
    message: "Hello, \{req.name}",
    mood: req.mood,
    total: req.extras.values().fold(init=0L, (a, b) => a + b),
    echo_headers: echoed,
    deadline_ms: match ctx.deadline_millis {
      Some(ms) => ms.to_int64()
      None => -1L
    },
  }
}

///|
#rpc.method
fn Greeter::count_to(self : Greeter, req : Upto) -> Array[Number] {
  ignore(self)
  Array::makei(req.n, i => { value: i + 1, })
}

///|
#rpc.method
fn Greeter::sum(self : Greeter, req : Array[Number]) -> Number {
  ignore(self)
  { value: req.fold(init=0, (a, x) => a + x.value), }
}

///|
#rpc.method
fn Greeter::echo(self : Greeter, req : Array[Number]) -> Array[Number] {
  ignore(self)
  req.rev()
}

///|
#rpc.method
fn Greeter::batch_echo(self : Greeter, req : Batch) -> Batch {
  ignore(self)
  req
}
