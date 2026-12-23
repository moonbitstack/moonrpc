///|
/// Return `T` out of `Array[T]`, or `None`.
fn inside_array(ty : StringView) -> String? {
  let trimmed = ty.trim(chars=" ")
  if trimmed.has_prefix("Array[") && trimmed.has_suffix("]") {
    Some(
      trimmed
      .exact_view(start=6, end=trimmed.length() - 1)
      .trim(chars=" ")
      .to_owned(),
    )
  } else {
    None
  }
}

///|
/// Return `(message_type, is_repeated)` for an RPC request or reply type.
fn rpc_param_shape(ty : String) -> (String, Bool) {
  let trimmed = ty.trim(chars=" ").to_owned()
  match inside_array(trimmed[:]) {
    Some(elem) => (elem, true)
    None => (trimmed, false)
  }
}

///|
/// `say_hello` as `SayHello`.
fn pascal(name : String) -> String {
  let out = StringBuilder()
  let mut up = true
  for c in name {
    if c == '_' {
      up = true
    } else {
      out.write_char(if up { c.to_ascii_uppercase() } else { c })
      up = false
    }
  }
  out.to_string()
}

///|
fn quoted(text : String) -> String {
  @quote.string(text).to_string()
}
