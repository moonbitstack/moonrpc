///|
/// Run the same greeter registered as functions on the server.
///
///     moon run src/examples/guide/functional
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
fn main {
  let reply = @harness.round_trip(
    server => {
      server.register_unary("/greet.Greeter/SayHello", (_ctx, req) => {
        encode_text("Hello, " + decode_text(req))
      })
    },
    "/greet.Greeter/SayHello",
    encode_text("Ada"),
  ) catch {
    _ => abort("the call failed")
  }
  println(decode_text(reply))
}
