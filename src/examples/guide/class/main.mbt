///|
/// Run the same greeter written as a struct with methods.
///
///     moon run src/examples/guide/class
struct Greeter {
  prefix : String
}

///|
fn encode_text(text : String) -> Bytes {
  let buf = @buffer.Buffer()
  @pbwire.append_tag(buf, 1, LengthDelimited)
  @pbwire.append_string(buf, text[:])
  buf.to_bytes()
}

///|
fn decode_text(msg : Bytes) -> String {
  try {
    let (_, _, next) = @pbwire.consume_tag(msg[:], at=0, limit=msg.length())
    let (s, _) = @pbwire.consume_string(msg[:], at=next, limit=msg.length())
    s
  } catch {
    _ => ""
  }
}

///|
fn Greeter::say_hello(self : Greeter, req : Bytes) -> Bytes {
  encode_text(self.prefix + ", " + decode_text(req))
}

///|
fn Greeter::register(self : Greeter, server : @moonrpc.H2Server) -> Unit {
  server.register_unary("/greet.Greeter/SayHello", (_ctx, req) => {
    self.say_hello(req)
  })
}

///|
fn main {
  let reply = @harness.round_trip(
    server => Greeter::{ prefix: "Hello", }.register(server),
    "/greet.Greeter/SayHello",
    encode_text("Ada"),
  ) catch {
    _ => abort("the call failed")
  }
  println(decode_text(reply))
}
