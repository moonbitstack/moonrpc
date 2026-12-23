// Schema registry backed by `moonproto/reflect`, `moonproto/dynamic`,
// `moonproto/proto`, `moonproto/json`, and `moonproto/parser`.

///|
fn strip_leading_dot(name : String) -> String {
  if name.length() > 0 && name[0] == '.' {
    name[1:].to_owned()
  } else {
    name
  }
}

///|
fn register_message_tree(
  types : @mpreflect.Types,
  message : @mpreflect.MessageDescriptor,
) -> Unit {
  types.register_message(@mpdyn.new_message_type(message)) catch {
    _ => ()
  }
  for nested in message.nested_messages {
    register_message_tree(types, nested)
  }
  for item in message.nested_enums {
    types.register_enum(@mpdyn.new_enum_type(item)) catch {
      _ => ()
    }
  }
}

///|
/// A schema compiled from `.proto` files or built from runtime descriptors,
/// used by Connect's JSON codec and dynamic message inspection.
pub struct Schema {
  files : @mpreflect.Files
}

///|
/// An empty schema.
pub fn Schema::empty() -> Schema {
  { files: @mpreflect.Files::new(), }
}

///|
/// Build a schema from runtime file descriptors and register all declared
/// messages and enums in `@mpreflect.global_types` so `google.protobuf.Any`
/// and well-known types resolve during JSON encoding/decoding.
pub fn Schema::of(files : Array[@mpreflect.FileDescriptor]) -> Schema {
  @mpknown.register_all()
  let registry = @mpreflect.Files::new()
  for file in files {
    registry.register(file) catch {
      _ => ()
    }
    @mpreflect.global_files.register(file) catch {
      _ => ()
    }
    for m in file.messages {
      register_message_tree(@mpreflect.global_types, m)
    }
    for e in file.enums {
      @mpreflect.global_types.register_enum(@mpdyn.new_enum_type(e)) catch {
        _ => ()
      }
    }
  }
  { files: registry, }
}

///|
/// Compile `(filename, source)` `.proto` files into a schema.
pub fn Schema::compile(
  sources : Array[(String, String)],
) -> Schema raise @mpparser.Refused {
  Schema::of(@mpparser.compile_files(sources))
}

///|
fn Schema::find_message(
  self : Schema,
  name : String,
) -> @mpreflect.MessageDescriptor raise {
  let clean = strip_leading_dot(name)
  match self.files.find_message_by_name(clean) {
    Some(d) => d
    None =>
      match @mpreflect.global_files.find_message_by_name(clean) {
        Some(d) => d
        None => fail("unknown message type: " + name)
      }
  }
}

///|
/// Decode protobuf binary `body` as message `name` and convert to JSON.
pub fn Schema::to_json(
  self : Schema,
  name : String,
  body : Bytes,
) -> Json raise {
  let desc = self.find_message(name)
  let msg = @mpdyn.Message::new(desc)
  @mpproto.decode(body[:], msg)
  @mpjson.to_json(msg)
}

///|
/// Convert JSON `value` as message `name` and encode to protobuf binary bytes.
pub fn Schema::to_bytes(
  self : Schema,
  name : String,
  value : Json,
) -> Bytes raise {
  let desc = self.find_message(name)
  let msg = @mpdyn.Message::new(desc)
  @mpjson.from_json(msg, value)
  @mpproto.encode(msg)
}
