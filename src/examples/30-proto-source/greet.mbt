// `greet.proto`, as declarations using `#proto.*` (from `moonproto`) and
// `#rpc.*` (from `moonrpc`).

///|
#proto.enum
pub enum Mood {
  Unspecified = 0
  Calm = 1
  Glad = 2
  Grumpy = 5
}

///|
#proto.message(name="HelloReply.Badge")
pub struct Badge {
  mut label : String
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
  mut badge : Badge
}

///|
#proto.message
pub struct HelloReply {
  mut message : String
  mut call_count : Int64
  scores : Array[Int32]
  mut ratio : Double
  badges : Array[Badge]
  mut portrait : Bytes
  mut cached : Bool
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
#rpc.service(name="greet.v1.Greeter")
pub struct Greeter {
  greeting : String
}

///|
#rpc.method
fn Greeter::say_hello(self : Greeter, req : HelloRequest) -> HelloReply {
  {
    message: "\{self.greeting}, \{req.nickname.unwrap_or(req.name)}",
    call_count: req.extras.get("calls").unwrap_or(0L),
    scores: req.tags.map(t => t.length()),
    ratio: 0.5,
    badges: [{ label: if req.mood is Grumpy { "grumpy" } else { "calm" }, }],
    portrait: @utf8.encode(req.badge.label),
    cached: req.mood is Calm,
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
