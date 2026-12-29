///|
fn emit_service(
  e : Emitter,
  service : Service,
  enums : Array[Enum],
  methods : Array[Function],
) -> Unit {
  let prefix = lower_first(service.name)
  let names = enums.map(x => x.name)
  for func in methods {
    if func.exceptions.length() > 0 {
      emit_error_enum(e, service.name, func)
    }
  }

  // The server side: one handler per method, registered under its wire name.
  e.line(0, "pub fn register_\{prefix}(")
  e.line(1, "processor : @thrift.Processor,")
  for func in methods {
    let params = func.params.map(p => moon_type(p.ty)).join(", ")
    let ret = match func.ret {
      Some(ty) => moon_type(ty)
      None => "Unit"
    }
    let ret = if func.exceptions.length() > 0 {
      "Result[\{ret}, \{error_name(service.name, func.name)}]"
    } else {
      ret
    }
    e.line(1, "\{func.name} : (\{params}) -> \{ret},")
  }
  e.line(0, ") -> Unit {")
  for func in methods {
    let register = if func.oneway { "add_oneway" } else { "add" }
    e.line(1, "processor.\{register}(\"\{func.name}\", proto => {")
    for param in func.params {
      e.line(
        2,
        "let mut arg_\{param.name} : \{moon_type(param.ty)} = \{default_of(param.ty, enums)}",
      )
    }
    e.line(2, "for ;; {")
    if func.params.length() > 0 {
      e.line(3, "let (field_type, field_id) = proto.read_field_begin()")
    } else {
      e.line(3, "let (field_type, _) = proto.read_field_begin()")
    }
    e.line(3, "if field_type == @thrift.type_stop {")
    e.line(4, "break")
    e.line(3, "}")
    if func.params.length() > 0 {
      e.line(3, "match field_id {")
      for param in func.params {
        e.line(
          4,
          "\{param.id} => arg_\{param.name} = \{read_of(param.ty, names)}",
        )
      }
      e.line(4, "_ => @thrift.skip(proto, field_type)")
      e.line(3, "}")
    } else {
      e.line(3, "@thrift.skip(proto, field_type)")
    }
    e.line(2, "}")
    let args = func.params.map(p => "arg_" + p.name).join(", ")
    if func.exceptions.length() > 0 {
      e.line(2, "match \{func.name}(\{args}) {")
      match func.ret {
        Some(ty) => {
          e.line(3, "Ok(value) => {")
          e.line(4, "proto.write_field_begin(\{wire_type(ty, names)}, 0)")
          e.line(4, write_of(ty, "value", names))
          e.line(3, "}")
        }
        None => e.line(3, "Ok(_) => ()")
      }
      for ex in func.exceptions {
        let ty = moon_type(ex.ty)
        e.line(3, "Err(\{ty}(value)) => {")
        e.line(4, "proto.write_field_begin(@thrift.type_struct, \{ex.id})")
        e.line(4, "value.encode(proto)")
        e.line(3, "}")
      }
      e.line(2, "}")
    } else {
      match func.ret {
        Some(ty) => {
          e.line(2, "let result = \{func.name}(\{args})")
          e.line(2, "proto.write_field_begin(\{wire_type(ty, names)}, 0)")
          e.line(2, write_of(ty, "result", names))
        }
        None => e.line(2, "\{func.name}(\{args})")
      }
    }
    e.line(1, "})")
  }
  e.line(0, "}")
  e.blank()

  // The client side: one function per method, over any transport.
  for func in methods {
    let name = "\{prefix}_\{func.name}"
    let throwing = func.exceptions.length() > 0
    let ret = match func.ret {
      Some(ty) =>
        if throwing {
          "Result[\{moon_type(ty)}, \{error_name(service.name, func.name)}]"
        } else {
          moon_type(ty)
        }
      None =>
        if throwing {
          "Result[Unit, \{error_name(service.name, func.name)}]"
        } else {
          "Unit"
        }
    }
    e.line(0, "pub async fn[T : @thrift.Transport] \{name}(")
    e.line(1, "transport : T,")
    e.line(1, "proto : &@thrift.Protocol,")
    for param in func.params {
      e.line(1, "\{param.name} : \{moon_type(param.ty)},")
    }
    e.line(0, ") -> \{ret} raise @thrift.ThriftError {")
    let mut call = "@thrift"
    if func.oneway {
      // A ONEWAY method answers nothing: the generated call hands the frame to the
      // transport and returns, so the caller is never left waiting for a reply.
      call = call + ".oneway_call"
    } else if throwing {
      call = if func.ret is Some(_) {
        call + ".call_result"
      } else {
        call + ".call_result_unit"
      }
    } else if func.ret is Some(_) {
      call = call + ".call"
    } else {
      call = call + ".request"
    }
    if func.oneway {
      if func.params.length() == 0 {
        e.line(1, "\{call}(transport, proto, \"\{func.name}\", 1, _ => ())")
      } else {
        e.line(1, "\{call}(transport, proto, \"\{func.name}\", 1, proto => {")
        for param in func.params {
          e.line(
            2,
            "proto.write_field_begin(\{wire_type(param.ty, names)}, \{param.id})",
          )
          e.line(2, write_of(param.ty, param.name, names))
        }
        e.line(1, "})")
      }
    } else if throwing {
      if func.params.length() == 0 {
        e.line(1, "\{call}(transport, proto, \"\{func.name}\", 1, _ => (),")
      } else {
        e.line(1, "\{call}(transport, proto, \"\{func.name}\", 1, proto => {")
        for param in func.params {
          e.line(
            2,
            "proto.write_field_begin(\{wire_type(param.ty, names)}, \{param.id})",
          )
          e.line(2, write_of(param.ty, param.name, names))
        }
        e.line(1, "},")
      }
      match func.ret {
        Some(ty) => e.line(1, "proto => \{read_of(ty, names)},")
        None => ()
      }
      e.line(1, "(proto, id) => {")
      e.line(2, "match id {")
      for ex in func.exceptions {
        let ty = moon_type(ex.ty)
        e.line(3, "\{ex.id} => Some(\{ty}(\{ty}::decode(proto)))")
      }
      e.line(3, "_ => None")
      e.line(2, "}")
      e.line(1, "})")
    } else if func.params.length() == 0 {
      e.line(
        1,
        "\{call}(transport, proto, \"\{func.name}\", 1, _ => ()\{read_tail(func.ret, names)})",
      )
    } else {
      e.line(1, "\{call}(transport, proto, \"\{func.name}\", 1, proto => {")
      for param in func.params {
        e.line(
          2,
          "proto.write_field_begin(\{wire_type(param.ty, names)}, \{param.id})",
        )
        e.line(2, write_of(param.ty, param.name, names))
      }
      e.line(1, "}\{read_tail(func.ret, names)})")
    }
    e.line(0, "}")
    e.blank()
  }
}

///|
/// The `, proto => <read>` that closes a `@thrift.call`, empty for a method that returns
/// nothing.
fn read_tail(ret : TType?, enums : Array[String]) -> String {
  match ret {
    Some(ty) => ", proto => \{read_of(ty, enums)}"
    None => ""
  }
}

///|
fn lower_first(name : String) -> String {
  if name.length() == 0 {
    return name
  }
  let first = name.get_char(0).unwrap_or('a')
  first.to_ascii_lowercase().to_string() + name[1:].to_owned()
}

// ---------------------------------------------------------------- validation

///|
fn owner_of(doc : Linked) -> Map[String, Struct] {
  let owner : Map[String, Struct] = Map([])
  for s in doc.structs {
    owner[s.name] = s
  }
  owner
}

///|
/// A struct that contains itself by value has no default and no end to its codec.
/// Containers and `optional` fields break the chain, because their default is empty.
fn visit_cycle(
  name : String,
  owner : Map[String, Struct],
  done : Map[String, Bool],
  path : Array[String],
  file : String,
) -> Unit raise Refused {
  if done.get(name) is Some(_) {
    return
  }
  if path.contains(name) {
    let chain = path.join(" -> ")
    refuse(
      file,
      0,
      "`\{name}` contains itself by value (\{chain} -> \{name}); make the field optional or put it in a list",
    )
  }
  path.push(name)
  match owner.get(name) {
    Some(s) =>
      for f in s.fields {
        if !f.optional {
          if f.ty is Named(inner) && owner.get(inner) is Some(_) {
            visit_cycle(inner, owner, done, path, file)
          }
        }
      }
    None => ()
  }
  ignore(path.pop())
  done[name] = true
}

///|
fn check_cycles(doc : Linked, file : String) -> Unit raise Refused {
  let owner = owner_of(doc)
  let done : Map[String, Bool] = Map([])
  for s in doc.structs {
    visit_cycle(s.name, owner, done, [], file)
  }
}

///|
fn check_type(
  ty : TType,
  enums : Array[String],
  structs : Array[String],
  file : String,
) -> Unit raise Refused {
  match ty {
    Named(name) =>
      if !enums.contains(name) && !structs.contains(name) {
        refuse(
          file,
          0,
          "`\{name}` is not declared in this file or in anything it includes",
        )
      }
    List(inner) | Set(inner) => check_type(inner, enums, structs, file)
    Map(key, value) => {
      if key is Named(_) {
        refuse(
          file,
          0,
          "a map key must be a primitive or a string; `\{moon_type(key)}` is not",
        )
      }
      check_type(key, enums, structs, file)
      check_type(value, enums, structs, file)
    }
    _ => ()
  }
}

///|
/// A `throws` clause may name only a declared `exception`; a struct there would
/// generate a variant nobody can construct and would blame the wrong declaration.
fn check_throws(
  func : Function,
  exceptions : Array[String],
  structs : Array[String],
  file : String,
) -> Unit raise Refused {
  for ex in func.exceptions {
    match ex.ty {
      Named(name) =>
        if !exceptions.contains(name) {
          if structs.contains(name) {
            refuse(
              file,
              0,
              "`\{func.name}` throws `\{name}`, which is a struct; declare it as an `exception`",
            )
          } else {
            refuse(
              file,
              0,
              "`\{func.name}` throws `\{name}`, which is not declared in this file or in anything it includes",
            )
          }
        }
      _ =>
        refuse(
          file,
          0,
          "`\{func.name}` throws something that is not a named exception",
        )
    }
  }
}
