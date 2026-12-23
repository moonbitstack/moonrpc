///|
fn flat(code : String) -> String {
  let out = StringBuilder()
  for c in code {
    if c != ' ' && c != '\n' {
      out.write_char(c)
    }
  }
  out
  .to_string()
  .replace_all(old=",)", new=")")
  .replace_all(old=",]", new="]")
  .replace_all(old=",}", new="}")
}

///|
fn generate(source : String) -> String raise {
  flat(@gen.render(Rpc::{ }, [("svc.mbt", source)]))
}

///|
fn refused(source : String) -> String {
  try {
    ignore(generate(source))
    ""
  } catch {
    e => "\{e}"
  }
}

///|
test "service generates register, client, and combined descriptor over #proto.message" {
  let code = generate(
    (
      #|#proto.message
      #|pub struct A { mut x : Int }
      #|
      #|#rpc.service(name="pkg.sub.Svc")
      #|pub struct Svc {}
      #|
      #|#rpc.method
      #|fn Svc::get_one(self : Svc, ctx : RpcContext, req : A) -> A { ignore((self, ctx)); req }
      #|
      #|#rpc.method(name="Many")
      #|fn Svc::many(self : Svc, req : A) -> Array[A] { ignore(self); [req] }
      #|
      #|#rpc.method
      #|fn Svc::gather(self : Svc, req : Array[A]) -> A raise { ignore(self); req[0] }
      #|
      #|#rpc.method
      #|fn Svc::chat(self : Svc, req : Array[A]) -> Array[A] { ignore(self); req }
    ),
  )
  assert_true(
    code.contains(
      flat(
        "server.register_handler(\"/pkg.sub.Svc/GetOne\", @moonrpc.unary(A::new(), (ctx, req : A) => Svc::get_one(self, ctx, req)))",
      ),
    ),
  )
  assert_true(
    code.contains(
      flat(
        "@moonrpc.server_streaming(A::new(), (_ctx, req : A) => Svc::many(self, req))",
      ),
    ),
  )
  assert_true(
    code.contains(
      flat("@moonrpc.client_streaming(A::new(), (_ctx, req : Array[A])"),
    ),
  )
  assert_true(
    code.contains(flat("@moonrpc.bidi(A::new(), (_ctx, req : Array[A])")),
  )
  assert_true(code.contains(flat("pub struct SvcClient[C]")))
  assert_true(code.contains(flat("reply(A::new())")))
  assert_true(code.contains(flat("replies(A::new())")))
  assert_true(code.contains(flat("proto_file_descriptor_proto()")))
  assert_true(code.contains(flat("input_type: \".pkg.sub.A\"")))
}

///|
test "legacy #rpc.message and #rpc.enum are refused with migration guidance" {
  let cases = [
    ("#rpc.message\nstruct A { x : Int }", "moved to moonproto"),
    ("#rpc.enum\nenum E { A }", "moved to moonproto"),
    ("struct A { #rpc.field(number=\"1\")\n x : Int }", "moved to moonproto"),
    ("struct A { #rpc.skip\n x : Int }", "moved to moonproto"),
    (
      "#rpc.service\nstruct S {}\n#rpc.method\nfn S::m(self : S, req : Int) -> Int { ignore(self); req }",
      "is not a `#proto.message`",
    ),
    (
      "#proto.message\nstruct A { mut x : Int }\n#rpc.service(name=\"a.S\")\nstruct S {}\n#rpc.service(name=\"b.T\")\nstruct T {}",
      "share a package",
    ),
    (
      "#proto.message\nstruct A { mut x : Int }\n#rpc.method\nfn f(req : A) -> A { req }",
      "goes on a method of a `#rpc.service`",
    ),
  ]
  for c in cases {
    let got = refused(c.0)
    if !got.contains(c.1) {
      fail("\{c.1} not in: \{got}")
    }
  }
}

///|
test "plain files produce empty output" {
  assert_eq(
    generate("struct Plain { x : Int }"),
    "//Generatedbymoonrpcfromsvc.mbt.Editthosefiles,notthisone.",
  )
  assert_eq(pascal("say_hello"), "SayHello")
}
