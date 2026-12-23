// The well-known files channelz.proto imports, reused directly from `moonproto`.

///|
/// `google/protobuf/timestamp.proto`.
pub fn timestamp_file() -> @mpreflect.FileDescriptor {
  @protobuf.file_descriptor_google_protobuf_timestamp_proto() catch {
    _ => abort("moonproto: timestamp descriptor failed")
  }
}

///|
/// `google/protobuf/duration.proto`.
pub fn duration_file() -> @mpreflect.FileDescriptor {
  @protobuf.file_descriptor_google_protobuf_duration_proto() catch {
    _ => abort("moonproto: duration descriptor failed")
  }
}

///|
/// `google/protobuf/any.proto`.
pub fn any_file() -> @mpreflect.FileDescriptor {
  @protobuf.file_descriptor_google_protobuf_any_proto() catch {
    _ => abort("moonproto: any descriptor failed")
  }
}

///|
/// `google/protobuf/wrappers.proto`.
pub fn wrappers_file() -> @mpreflect.FileDescriptor {
  @protobuf.file_descriptor_google_protobuf_wrappers_proto() catch {
    _ => abort("moonproto: wrappers descriptor failed")
  }
}

///|
/// Every dependency file, in the order channelz.proto imports them.
pub fn well_known_files() -> Array[@mpreflect.FileDescriptor] {
  [any_file(), duration_file(), timestamp_file(), wrappers_file()]
}
