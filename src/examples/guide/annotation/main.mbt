///|
/// Run the annotation-declared service against the pure engines in memory.
///
///     moon run src/examples/guide/annotation
fn main {
  let req = @proto.encode(HelloRequest::{ name: "Ada", }) catch {
    _ => abort("the request did not encode")
  }
  let reply = @harness.round_trip(
    server => Greeter::{ }.register(server),
    "/greet.Greeter/SayHello",
    req,
  ) catch {
    _ => abort("the call failed")
  }
  let out = HelloReply::new()
  @proto.decode(reply[:], out) catch {
    _ => abort("the reply did not decode")
  }
  println(out.message)
}
