///|
fn Linker::read(
  self : Linker,
  file : String,
  source : String,
  prefix : String,
) -> Unit raise Refused {
  let doc = parse(file, source)
  let locals = doc.structs.map(s => s.name)
  let names = doc.enums.map(e => e.name)
  let aliases = doc.typedefs.map(t => t.name)
  let declared = locals + names + aliases
  let includes = doc.includes.map(p => include_prefix(p))

  // Read the includes first: a reference into one needs that file to have been given
  // its prefix already.
  for path in doc.includes {
    let resolved = join(dir_of(file), path)
    let inc_prefix = include_prefix(path)
    let known = self.prefix_path.get(inc_prefix)
    match known {
      Some(other) if other != resolved =>
        refuse(
          file,
          0,
          "two included files are both named `\{basename(path)}`; rename one of them",
        )
      _ => ()
    }
    match self.seen.get(resolved) {
      Some(existing) if existing != inc_prefix =>
        refuse(file, 0, "`\{path}` is included twice under different names")
      Some(_) => ()
      None => {
        self.seen[resolved] = inc_prefix
        self.prefix_path[inc_prefix] = resolved
        match (self.load)(resolved) {
          Some(text) => self.read(resolved, text, inc_prefix)
          None =>
            refuse(
              file,
              0,
              "cannot read the included file `\{path}` (looked for \{resolved})",
            )
        }
      }
    }
  }

  for item in doc.structs {
    let fields = item.fields.map(f => {
      let ty = self.rename_type(f.ty, file, prefix, declared, includes)
      { id: f.id, name: f.name, ty, optional: f.optional, }
    })
    self.structs.push({
      name: global_name(prefix, item.name),
      fields,
      kind: item.kind,
    })
  }
  for item in doc.enums {
    self.enums.push({
      name: global_name(prefix, item.name),
      values: item.values,
    })
  }
  // An alias keeps a name here so a reference to it can be resolved later; the name is
  // substituted away before anything is generated.
  for item in doc.typedefs {
    let ty = self.rename_type(item.ty, file, prefix, declared, includes)
    let name = global_name(prefix, item.name)
    self.aliases[name] = ty
    self.alias_order.push(name)
  }
  for item in doc.constants {
    let ty = self.rename_type(item.ty, file, prefix, declared, includes)
    let value = self.rename_value(item.value, file, prefix, declared, includes)
    let name = const_name(prefix, item.name)
    match self.const_names.get(name) {
      Some(other) =>
        refuse(
          file,
          item.line,
          "`\{item.name}` and `\{other}` are both written as `\{name}` in the output; rename one",
        )
      None => self.const_names[name] = item.name
    }
    self.constants.push({ name, ty, value, line: item.line, })
  }
  for service in doc.services {
    let base = match service.base {
      Some(name) =>
        match split_dot(name) {
          Some((qualifier, rest)) =>
            if includes.contains(qualifier) {
              Some(global_name(qualifier, rest))
            } else {
              refuse(
                file,
                0,
                "`\{service.name}` extends `\{name}`, but no include brings in `\{qualifier}`",
              )
            }
          None => Some(global_name(prefix, name))
        }
      None => None
    }
    let functions = service.functions.map(f => {
      let params = f.params.map(p => {
        let ty = self.rename_type(p.ty, file, prefix, declared, includes)
        { id: p.id, name: p.name, ty, }
      })
      let ret = match f.ret {
        Some(ty) => Some(self.rename_type(ty, file, prefix, declared, includes))
        None => None
      }
      let exceptions = f.exceptions.map(x => {
        let ty = self.rename_type(x.ty, file, prefix, declared, includes)
        { id: x.id, name: x.name, ty, }
      })
      { name: f.name, ret, params, exceptions, oneway: f.oneway, }
    })
    let named = { name: global_name(prefix, service.name), base, functions, }
    self.all[named.name] = named
    if prefix == "" {
      self.root.push(named)
    }
  }
}

///|
/// Substitute aliases until a real type is reached. `stack` is the chain being expanded,
/// which is how an alias of itself is caught instead of looping.
fn expand(
  ty : TType,
  aliases : Map[String, TType],
  stack : Array[String],
  file : String,
) -> TType raise Refused {
  match ty {
    Named(name) =>
      match aliases.get(name) {
        Some(target) => {
          if stack.contains(name) {
            refuse(
              file,
              0,
              "`\{name}` is an alias of itself (\{stack.join(" -> ")} -> \{name})",
            )
          }
          stack.push(name)
          let out = expand(target, aliases, stack, file)
          ignore(stack.pop())
          out
        }
        None => Named(name)
      }
    List(inner) => List(expand(inner, aliases, stack, file))
    Set(inner) => Set(expand(inner, aliases, stack, file))
    Map(key, value) =>
      Map(
        expand(key, aliases, stack, file),
        expand(value, aliases, stack, file),
      )
    _ => ty
  }
}

///|
fn expand_function(
  func : Function,
  aliases : Map[String, TType],
  file : String,
) -> Function raise Refused {
  let params = func.params.map(p => {
    let ty = expand(p.ty, aliases, [], file)
    ({ id: p.id, name: p.name, ty, } : Param)
  })
  let ret = match func.ret {
    Some(ty) => Some(expand(ty, aliases, [], file))
    None => None
  }
  let exceptions = func.exceptions.map(x => {
    let ty = expand(x.ty, aliases, [], file)
    ({ id: x.id, name: x.name, ty, } : Param)
  })
  ({ name: func.name, ret, params, exceptions, oneway: func.oneway, } : Function)
}

///|
fn expand_service(
  service : Service,
  aliases : Map[String, TType],
  file : String,
) -> Service raise Refused {
  let functions = service.functions.map(f => expand_function(f, aliases, file))
  ({ name: service.name, base: service.base, functions, } : Service)
}

///|
/// Fold `file`'s includes into it. `load` is what reads an included file, so the
/// compiler itself stays free of a file system and a test can hand in a map.
pub fn link(
  file : String,
  source : String,
  load : Loader,
) -> Linked raise Refused {
  let linker : Linker = {
    load,
    seen: Map([]),
    prefix_path: Map([]),
    structs: [],
    enums: [],
    aliases: Map([]),
    alias_order: [],
    constants: [],
    const_names: Map([]),
    all: Map([]),
    root: [],
  }
  linker.seen[file] = ""
  linker.read(file, source, "")
  let aliases = linker.aliases
  // Expand every alias once, so one that loops is refused even if nothing uses it yet.
  for name in linker.alias_order {
    ignore(expand(Named(name), aliases, [], file))
  }
  let structs = linker.structs.map(s => {
    let fields = s.fields.map(f => {
      let ty = expand(f.ty, aliases, [], file)
      ({ id: f.id, name: f.name, ty, optional: f.optional, } : Field)
    })
    ({ name: s.name, kind: s.kind, fields, } : Struct)
  })
  let by_service : Map[String, Service] = Map([])
  for name, service in linker.all {
    by_service[name] = expand_service(service, aliases, file)
  }
  let services = linker.root.map(s => expand_service(s, aliases, file))
  let constants = linker.constants.map(c => {
    let ty = expand(c.ty, aliases, [], file)
    ({ name: c.name, ty, value: c.value, line: c.line, } : Constant)
  })
  { structs, enums: linker.enums, services, by_service, constants, }
}
