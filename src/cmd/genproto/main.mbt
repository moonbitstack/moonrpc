///|
async fn main {
  let check = @env.args().contains("--check")
  let any_desc = @protobuf.file_descriptor_google_protobuf_any_proto()
  let any_proto = @mpdesc.to_file_descriptor_proto(any_desc)
  let targets = [
    (
      "proto/health.proto", "src/gen/health.g.mbt", "grpc/health/v1/health.proto",
    ),
    (
      "proto/reflection.proto", "src/gen/reflection.g.mbt", "grpc/reflection/v1/reflection.proto",
    ),
    ("proto/status.proto", "src/gen/status.g.mbt", "google/rpc/status.proto"),
  ]
  let parsed : Array[(@mpdesc.FileDescriptorProto, String)] = []
  let symbols = @mpgen.Symbols::new()
  symbols.add_file(any_proto)
  for target in targets {
    let text = @fs.read_file(target.0).text()
    let file = @mpparser.parse(target.2, text)
    symbols.add_file(file)
    parsed.push((file, target.1))
  }
  let mut drift = false
  for entry in parsed {
    let (file, out_path) = entry
    let source = @mpgen.generate_source_with(file, symbols)
    if check {
      let existing = @fs.read_file(out_path).text() catch { _ => "" }
      if existing != source {
        println(
          "\{out_path} is out of date; run `moon run src/cmd/genproto --target native`",
        )
        drift = true
      }
    } else {
      @fs.write_file(out_path, source)
      println("wrote \{out_path}")
    }
  }
  if drift {
    abort("generated proto files are out of date")
  }
}
