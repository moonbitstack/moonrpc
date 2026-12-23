///|
#proto.enum
pub enum Mood {
  Calm = 0
  Glad = 1
  Grumpy = 5
}

///|
#proto.message
pub struct HelloRequest {
  mut name : String
  #proto.field(number="4")
  tags : Array[String]
  mut nickname : String?
  mut mood : Mood
  extras : Map[String, Int64]
}

///|
#proto.message(name="HelloReply.Badge")
pub struct Badge {
  mut label : String
}

///|
#proto.message
pub struct HelloReply {
  mut message : String
  mut calls : Int64
  scores : Array[Int32]
  mut ratio : Double
  badges : Array[Badge]
  #proto.skip
  cached : Bool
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
#rpc.service(name="greet.Greeter")
pub struct Greeter {
  greeting : String
}

///|
#rpc.method
fn Greeter::say_hello(
  self : Greeter,
  ctx : @moonrpc.RpcContext,
  req : HelloRequest,
) -> HelloReply raise {
  if req.name == "" {
    raise @wire.StatusError(InvalidArgument, "a name, please")
  }
  ctx.add_header(b"x-greeter", b"annotated")
  let who = req.nickname.unwrap_or(req.name)
  {
    message: "\{self.greeting}, \{who}",
    calls: req.extras.get("calls").unwrap_or(9000000000),
    scores: req.tags.map(t => t.length()),
    ratio: 0.5,
    badges: if req.mood is Grumpy {
      [{ label: "grumpy", }]
    } else {
      []
    },
    cached: false,
  }
}

///|
#rpc.method
fn Greeter::count_to(self : Greeter, req : Upto) -> Array[Number] {
  ignore(self)
  Array::makei(req.n, i => { value: i + 1, })
}

///|
#rpc.method(name="Sum")
fn Greeter::add_up(self : Greeter, req : Array[Number]) -> Number {
  ignore(self)
  { value: req.fold(init=0, (acc, x) => acc + x.value), }
}

///|
#rpc.method
fn Greeter::echo(self : Greeter, req : Array[Number]) -> Array[Number] {
  ignore(self)
  req.rev()
}
