///|
/// `#rpc.service` on structs and `#rpc.method` on their methods, generating
/// `Service::register`, `ServiceClient[C]`, and `descriptor()` combining the
/// file's `proto_file_descriptor_proto()` (from `moonproto/cmd/proto`) with
/// the RPC services.
///
/// Message and enum annotations (`#proto.message`, `#proto.enum`, `#proto.field`,
/// `#proto.value`, `#proto.skip`) live in `moonbitstack/moonproto`.
priv struct Rpc {}

///|
impl @gen.Generator for Rpc with fn name(_) {
  "moonrpc"
}

///|
let service_spec : @attr.Spec = @attr.Spec::new("rpc.service").optional(
  "name",
  Str,
)

///|
let method_spec : @attr.Spec = @attr.Spec::new("rpc.method").optional(
  "name",
  Str,
)

///|
let proto_msg_spec : @attr.Spec = @attr.Spec::new("proto.message")
  .optional("name", Str)
  .optional("pkg", Str)

///|
fn at(attr : @attribute.Attribute, file : String) -> String {
  "\{file}:\{attr.loc.start.lnum}:\{attr.loc.start.column()}"
}

///|
fn rpc_attrs(
  attrs : @list.List[@attribute.Attribute],
  file : String,
) -> Array[@attribute.Attribute] raise {
  for attr in attrs {
    if @attr.name_of(attr) is None && attr.raw.has_prefix("#rpc.") {
      fail("\{at(attr, file)}: `\{attr.raw}` does not parse as an annotation")
    }
  }
  @attr.under(attrs, "rpc")
}

///|
fn single(
  found : Array[@attribute.Attribute],
  names : Array[String],
  what : String,
  file : String,
) -> @attribute.Attribute? raise {
  for attr in found {
    guard @attr.name_of(attr) is Some(n) && names.contains(n) else {
      let n = @attr.name_of(attr).unwrap_or("?")
      if n
        is ("rpc.message" | "rpc.enum" | "rpc.field" | "rpc.value" | "rpc.skip") {
        fail(
          "\{at(attr, file)}: `#\{n}` moved to moonproto; use `#proto.*` and `moonproto/cmd/proto`",
        )
      }
      fail("\{at(attr, file)}: `#\{n}` does not go on \{what}")
    }
  }
  match found {
    [] => None
    [one] => Some(one)
    [_, second, ..] => fail("\{at(second, file)}: one `#rpc.*` per declaration")
  }
}

///|
priv struct Service {
  name : String
  public : Bool
  register : Array[String]
  methods : Array[String]
  calls : Array[String]
}

///|
priv struct Out {
  messages : Map[String, String]
  services : Map[String, Service]
  order : Array[String]
  mut pkg : String?
}

///|
fn parent_of(proto : String) -> String? {
  match proto.rev_find(".") {
    Some(i) => Some(proto.exact_view(end=i).to_owned())
    None => None
  }
}

///|
fn simple_of(proto : String) -> String {
  match proto.rev_find(".") {
    Some(i) => proto.exact_view(start=i + 1).to_owned()
    None => proto
  }
}

///|
fn full_name(out : Out, proto : String) -> String {
  match out.pkg {
    Some(p) if p != "" => "." + p + "." + proto
    _ => "." + proto
  }
}

///|
fn is_context(ty : String) -> Bool {
  ty is ("RpcContext" | "@moonrpc.RpcContext" | "@stream.RpcContext")
}

///|
fn rpc_method(
  out : Out,
  service : Service,
  owner : String,
  attr : @attribute.Attribute,
  name : String,
  params : ArrayView[@gen.Param],
  returns : String?,
  file : String,
) -> Unit raise {
  let where_ = at(attr, file)
  let args = method_spec.bind(attr)
  let rpc_name = args.str("name").unwrap_or(pascal(name))
  guard params is [{ name: Some("self"), .. }, .. rest] else {
    fail("\{where_}: an RPC method takes `self` first")
  }
  let call = ["self"]
  let mut injected = false
  let mut request = None
  for param in rest {
    guard param.name is Some(p) &&
      param.ty is Some(ty) &&
      param.pass is Positional else {
      fail(
        "\{where_}: parameters after `self` are positional, with a name and a type",
      )
    }
    if is_context(ty) {
      injected = true
      call.push("ctx")
    } else if request is None {
      request = Some((p, ty))
      call.push("req")
    } else {
      fail("\{where_}: an RPC method takes one request, `\{p}` is a second")
    }
  }
  guard request is Some((req_name, req_ty)) else {
    fail("\{where_}: an RPC method takes a request message")
  }
  guard returns is Some(rep_ty) else {
    fail("\{where_}: an RPC method must declare a reply message type")
  }
  let (req_msg, client_streaming) = rpc_param_shape(req_ty)
  let (rep_msg, server_streaming) = rpc_param_shape(rep_ty)
  if !out.messages.contains(req_msg) {
    fail("\{where_}: request type `\{req_msg}` is not a `#proto.message` here")
  }
  if !out.messages.contains(rep_msg) {
    fail("\{where_}: reply type `\{rep_msg}` is not a `#proto.message` here")
  }
  let builder = match (client_streaming, server_streaming) {
    (false, false) => "unary"
    (false, true) => "server_streaming"
    (true, false) => "client_streaming"
    (true, true) => "bidi"
  }
  let path = "/\{service.name}/\{rpc_name}"
  let ctx = if injected { "ctx" } else { "_ctx" }
  service.register.push(
    "server.register_handler(\{quoted(path)}, @moonrpc.\{builder}(\{req_msg}::new(), (\{ctx}, req : \{req_ty}) => \{owner}::\{name}(\{call.join(", ")})))",
  )
  service.methods.push(
    "@desc.MethodDescriptorProto::{ name: \{quoted(rpc_name)}, input_type: \{quoted(full_name(out, out.messages[req_msg]))}, output_type: \{quoted(full_name(out, out.messages[rep_msg]))}, client_streaming: \{client_streaming}, server_streaming: \{server_streaming} }",
  )
  let requests = if client_streaming {
    "\{req_name}.map(m => @proto.encode(m) catch { e => raise @wire.StatusError(Internal, \"grpc: error marshalling request: \\{e}\") })"
  } else {
    "[@proto.encode(\{req_name}) catch { e => raise @wire.StatusError(Internal, \"grpc: error marshalling request: \\{e}\") }]"
  }
  let take = if server_streaming {
    "replies(\{rep_msg}::new())"
  } else {
    "reply(\{rep_msg}::new())"
  }
  let vis = if service.public { "pub " } else { "" }
  service.calls.push(
    (
      $|\{vis}async fn[C : @moonrpc.Caller] \{owner}Client::\{name}(
      $|  self : \{owner}Client[C],
      $|  \{req_name} : \{req_ty},
      $|  metadata? : Array[@moonrpc.Header],
      $|  timeout_millis? : Int32,
      $|  retry? : @moonrpc.Retry,
      $|) -> \{rep_ty} {
      $|  self.channel.invoke(\{quoted(path)}, \{requests}, metadata.unwrap_or([]), timeout_millis, retry).\{take}
      $|}
    ),
  )
}

///|
impl @gen.Generator for Rpc with fn generate(_, decls) {
  let out : Out = {
    messages: Map([]),
    services: Map([]),
    order: [],
    pkg: None,
  }
  // Pass 1: collect `#proto.message` structs and `#rpc.service` structs.
  for decl in decls {
    match decl {
      Struct(name~, attrs~, public~, file~, ..) => {
        for pattr in @attr.under(attrs, "proto") {
          if @attr.name_of(pattr) is Some("proto.message") {
            let pargs = proto_msg_spec.bind(pattr)
            out.messages[name] = pargs.str("name").unwrap_or(name)
          }
        }
        guard single(rpc_attrs(attrs, file), ["rpc.service"], "a struct", file)
          is Some(attr) else {
          continue
        }
        let full = service_spec.bind(attr).str("name").unwrap_or(name)
        let pkg = parent_of(full).unwrap_or("")
        match out.pkg {
          Some(p) if p != pkg =>
            fail(
              "\{at(attr, file)}: services in one file share a package; `\{pkg}` differs from `\{p}`",
            )
          _ => out.pkg = Some(pkg)
        }
        out.services[name] = {
          name: full,
          public,
          register: [],
          methods: [],
          calls: [],
        }
        out.order.push(name)
      }
      Enum(attrs~, file~, ..) =>
        ignore(single(rpc_attrs(attrs, file), [], "an enum", file))
      _ => ()
    }
  }
  // Pass 2: validate rejected field/constructor `#rpc.*` attributes and collect methods.
  for decl in decls {
    match decl {
      Struct(fields~, file~, ..) =>
        for field in fields {
          ignore(single(rpc_attrs(field.attrs, file), [], "a field", file))
        }
      Func(owner~, name~, params~, returns~, attrs~, file~, ..) => {
        guard single(rpc_attrs(attrs, file), ["rpc.method"], "a function", file)
          is Some(attr) else {
          continue
        }
        guard owner is Some(ty) && out.services.get(ty) is Some(service) else {
          fail(
            "\{at(attr, file)}: `#rpc.method` goes on a method of a `#rpc.service`",
          )
        }
        rpc_method(out, service, ty, attr, name, params, returns, file)
      }
      Other(..) | Enum(..) => ()
    }
  }
  if out.services.is_empty() {
    return @quote.join([])
  }
  let items = []
  let services = []
  for ty in out.order {
    let s = out.services[ty]
    let vis = if s.public { "pub " } else { "" }
    items.push(
      (
        $|\{vis}fn[R : @moonrpc.Registrar] \{ty}::register(self : \{ty}, server : R) -> Unit {
        $|  \{s.register.join("\n")}
        $|}
        $|
        $|\{vis}struct \{ty}Client[C] {
        $|  channel : C
        $|}
        $|
        $|\{vis}fn[C] \{ty}Client::new(channel : C) -> \{ty}Client[C] {
        $|  { channel, }
        $|}
      ),
    )
    items.append(s.calls)
    services.push(
      "@desc.ServiceDescriptorProto::{ name: \{quoted(simple_of(s.name))}, methods: [\{s.methods.join(", ")}] }",
    )
  }
  let desc_body = if out.messages.is_empty() {
    "@desc.build_file(@desc.FileDescriptorProto::{ name: \"rpc.proto\", package_name: \{quoted(out.pkg.unwrap_or(""))}, syntax: \"proto3\", message_type: [], enum_type: [], service: [\{services.join(", ")}], extension: [], dependency: [], public_dependency: [], edition: None, features: @desc.features_auto, options: [] }) catch { _ => abort(\"moonrpc: descriptor could not be built\") }"
  } else {
    "let base = proto_file_descriptor_proto()\n  let file : @desc.FileDescriptorProto = { name: base.name, package_name: base.package_name, syntax: base.syntax, message_type: base.message_type, enum_type: base.enum_type, service: [\{services.join(", ")}], extension: base.extension, dependency: base.dependency, public_dependency: base.public_dependency, edition: base.edition, features: base.features, options: base.options }\n  @desc.build_file(file) catch { _ => abort(\"moonrpc: descriptor could not be built\") }"
  }
  items.push(
    (
      $|///|
      $|pub fn descriptor() -> @reflect.FileDescriptor {
      $|  \{desc_body}
      $|}
    ),
  )
  @quote.items(items.join("\n\n")).render()
}
