// The `grpc.reflection.v1.ServerReflection` service (and its `v1alpha` alias),
// backed by generated `moonproto` messages (`src/gen/reflection.g.mbt`) and
// `moonproto/reflect` descriptors.

///|
/// The gRPC HTTP/2 path of the v1 reflection stream.
pub let reflection_v1_path : String = "/grpc.reflection.v1.ServerReflection/ServerReflectionInfo"

///|
/// The gRPC HTTP/2 path of the legacy v1alpha reflection stream.
pub let reflection_v1alpha_path : String = "/grpc.reflection.v1alpha.ServerReflection/ServerReflectionInfo"

///|
/// A decoded `ServerReflectionRequest`.
#derive(Eq)
pub(all) enum ReflectionRequest {
  ListServices(String)
  FileByFilename(String)
  FileContainingSymbol(String)
  FileContainingExtension(String, Int32)
  AllExtensionNumbers(String)
  Unsupported
}

///|
/// Decode a `ServerReflectionRequest` down to its `message_request` oneof arm.
pub fn decode_reflection_request(
  body : Bytes,
) -> ReflectionRequest raise @mpproto.Refused {
  let msg = @gen.ServerReflectionRequest::new()
  @mpproto.decode(body[:], msg)
  match msg.message_request {
    File_by_filename(name) => FileByFilename(name)
    File_containing_symbol(sym) => FileContainingSymbol(sym)
    File_containing_extension(ext) =>
      FileContainingExtension(ext.containing_type(), ext.extension_number())
    All_extension_numbers_of_type(name) => AllExtensionNumbers(name)
    List_services(host) => ListServices(host)
    NoMessage_request => Unsupported
  }
}

///|
/// Encode a `ServerReflectionRequest` carrying a single oneof arm.
pub fn encode_reflection_request(req : ReflectionRequest) -> Bytes {
  let msg = @gen.ServerReflectionRequest::new()
  match req {
    ListServices(v) => msg.set_message_request(List_services(v))
    FileByFilename(v) => msg.set_message_request(File_by_filename(v))
    FileContainingSymbol(v) =>
      msg.set_message_request(File_containing_symbol(v))
    FileContainingExtension(type_, number) => {
      let ext = @gen.ExtensionRequest::new()
      ext.set_containing_type(type_)
      ext.set_extension_number(number)
      msg.set_message_request(File_containing_extension(ext))
    }
    AllExtensionNumbers(v) =>
      msg.set_message_request(All_extension_numbers_of_type(v))
    Unsupported => ()
  }
  @mpproto.encode(msg) catch {
    _ => b""
  }
}

///|
/// A decoded `ServerReflectionResponse`.
#derive(Eq)
pub(all) enum ReflectionResponse {
  ServiceList(Array[String])
  FileDescriptors(Array[Bytes])
  ExtensionNumbers(String, Array[Int32])
  ReflectionError(Int32, String)
}

///|
fn encode_response(
  original : Bytes,
  arm : @gen.ServerReflectionResponse_Message_response,
) -> Bytes {
  let resp = @gen.ServerReflectionResponse::new()
  let req = @gen.ServerReflectionRequest::new()
  @mpproto.decode(original[:], req) catch {
    _ => ()
  }
  resp.set_original_request(@mpreflect.Message(req as &@mpreflect.Message))
  resp.set_message_response(arm)
  @mpproto.encode(resp) catch {
    _ => b""
  }
}

///|
fn encode_list_services_response(
  services : Array[String],
  original : Bytes,
) -> Bytes {
  let list = @gen.ListServiceResponse::new()
  for name in services {
    let svc = @gen.ServiceResponse::new()
    svc.set_name(name)
    list.service.push(svc)
  }
  encode_response(original, List_services_response(list))
}

///|
fn encode_file_descriptor_response(
  protos : Array[Bytes],
  original : Bytes,
) -> Bytes {
  let fdr = @gen.FileDescriptorResponse::new()
  for p in protos {
    fdr.file_descriptor_proto.push(p)
  }
  encode_response(original, File_descriptor_response(fdr))
}

///|
fn encode_error_response(
  code : Int32,
  message : String,
  original : Bytes,
) -> Bytes {
  let err = @gen.ErrorResponse::new()
  err.set_error_code(code)
  err.set_error_message(message)
  encode_response(original, Error_response(err))
}

///|
fn encode_extension_numbers_response(
  type_name : String,
  numbers : Array[Int32],
  original : Bytes,
) -> Bytes {
  let inner = @gen.ExtensionNumberResponse::new()
  inner.set_base_type_name(type_name)
  for n in numbers {
    inner.extension_number.push(n)
  }
  encode_response(original, All_extension_numbers_response(inner))
}

///|
/// Decode a `ServerReflectionResponse` down to its `message_response` arm.
pub fn decode_reflection_response(
  body : Bytes,
) -> ReflectionResponse raise @mpproto.Refused {
  let msg = @gen.ServerReflectionResponse::new()
  @mpproto.decode(body[:], msg)
  match msg.message_response {
    File_descriptor_response(fdr) => FileDescriptors(fdr.file_descriptor_proto)
    List_services_response(list) => ServiceList(list.service.map(s => s.name()))
    All_extension_numbers_response(ext) =>
      ExtensionNumbers(ext.base_type_name(), ext.extension_number)
    Error_response(err) =>
      ReflectionError(err.error_code(), err.error_message())
    NoMessage_response => ReflectionError(2, "empty response")
  }
}

///|
/// A `grpc.reflection.v1.ServerReflection` service backed by `moonproto/reflect`
/// file descriptors.
pub struct ReflectionService {
  files : Array[@mpreflect.FileDescriptor]
  by_symbol : Map[String, Int32]
  by_filename : Map[String, Int32]
  services : Array[String]
}

///|
/// An empty reflection service.
pub fn ReflectionService::new() -> ReflectionService {
  { files: [], by_symbol: Map([]), by_filename: Map([]), services: [], }
}

///|
/// Build a reflection service populated from a `moonproto/reflect.Files` registry.
pub fn ReflectionService::from_files(
  registry : @mpreflect.Files,
) -> ReflectionService {
  let refl = ReflectionService::new()
  for file in registry.all() {
    refl.add_file(file)
  }
  refl
}

///|
/// Register a `moonproto/reflect.FileDescriptor`.
pub fn ReflectionService::add_file(
  self : ReflectionService,
  file : @mpreflect.FileDescriptor,
) -> Unit {
  let idx = self.files.length()
  self.files.push(file)
  self.by_filename[file.path] = idx
  for sym in file.symbols() {
    self.by_symbol[sym] = idx
  }
  for name in file.service_names() {
    self.services.push(name)
  }
}

///|
/// Answer one `ServerReflectionRequest` with the encoded `ServerReflectionResponse`.
pub fn ReflectionService::handle(
  self : ReflectionService,
  request : Bytes,
) -> Bytes {
  let parsed = decode_reflection_request(request) catch {
    _ => return encode_error_response(3, "malformed request", request)
  }
  match parsed {
    ListServices(_) => encode_list_services_response(self.services, request)
    FileContainingSymbol(sym) =>
      match self.by_symbol.get(sym) {
        Some(i) => encode_file_descriptor_response(self.closed_set(i), request)
        None => encode_error_response(5, "symbol not found: " + sym, request)
      }
    FileByFilename(name) =>
      match self.by_filename.get(name) {
        Some(i) => encode_file_descriptor_response(self.closed_set(i), request)
        None => encode_error_response(5, "file not found: " + name, request)
      }
    FileContainingExtension(type_name, number) =>
      encode_error_response(
        5,
        "extension not found: " + type_name + " " + number.to_string(),
        request,
      )
    AllExtensionNumbers(type_name) =>
      if self.by_symbol.get(type_name) is Some(_) {
        encode_extension_numbers_response(type_name, [], request)
      } else {
        encode_error_response(5, "type not found: " + type_name, request)
      }
    Unsupported =>
      encode_error_response(12, "unsupported reflection request", request)
  }
}

///|
fn ReflectionService::closed_set(
  self : ReflectionService,
  index : Int32,
) -> Array[Bytes] {
  let out : Array[Bytes] = []
  let seen : Array[String] = []
  self.collect(index, out, seen)
  out
}

///|
fn ReflectionService::collect(
  self : ReflectionService,
  index : Int32,
  out : Array[Bytes],
  seen : Array[String],
) -> Unit {
  let file = self.files[index]
  if seen.contains(file.path) {
    return
  }
  seen.push(file.path)
  out.push(@mpdesc.encode_file(file))
  for name in file.dependencies {
    match self.by_filename.get(name) {
      Some(dep) => self.collect(dep, out, seen)
      None => ()
    }
  }
}

///|
/// The bidi handler backing `ServerReflectionInfo`.
pub fn ReflectionService::handler(self : ReflectionService) -> @stream.Handler {
  Bidi(_ctx => @stream.BidiHandler::{
    on_message: m => [self.handle(m)],
    on_end: () => [],
  })
}

///|
/// Register `ServerReflectionInfo` at both v1 and v1alpha paths.
pub fn ReflectionService::install(
  self : ReflectionService,
  server : @server.H2Server,
) -> Unit {
  server.register_handler(reflection_v1_path, self.handler())
  server.register_handler(reflection_v1alpha_path, self.handler())
}

///|
pub extend ReflectionRequest with Eq::{not_equal, equal}

///|
pub extend ReflectionResponse with Eq::{not_equal, equal}
