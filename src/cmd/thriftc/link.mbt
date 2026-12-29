// Linking: a file plus everything it includes, folded into one set of declarations.
//
// Thrift names a type from an included file by that file's basename — `shared.Person`.
// MoonBit has one namespace per package, so the link step gives each included file's
// types a prefix: `shared.Person` becomes `SharedPerson`. Names stay stable whatever
// order the includes are read in, and the wire format does not care either way.

///|
/// How an include is read: the path as written, resolved by the caller.
pub type Loader = (String) -> String?

///|
/// A document with its includes folded in.
pub(all) struct Linked {
  structs : Array[Struct]
  enums : Array[Enum]
  // The root file's services, with their base resolved.
  services : Array[Service]
  // Every service, the included ones too, by the name the output uses.
  by_service : Map[String, Service]
  // The constants of every file, since one package holds them all.
  constants : Array[Constant]
}

///|
fn split_dot(name : String) -> (String, String)? {
  for i in 0..<name.length() {
    if name.get_char(i) is Some('.') {
      return Some((name[0:i].to_owned(), name[i + 1:name.length()].to_owned()))
    }
  }
  None
}

///|
fn dir_of(path : String) -> String {
  let parsed = Some(@globpath.FsPath::parse(path, flavor=@globpath.Windows)) catch {
    _ => None
  }
  guard parsed is Some(p) && p.parent() is Some(parent) else { return "" }
  let s = parent.to_posix_string()
  if s == "." {
    ""
  } else {
    s
  }
}

///|
fn basename(path : String) -> String {
  let parsed = Some(@globpath.FsPath::parse(path, flavor=@globpath.Windows)) catch {
    _ => None
  }
  match parsed {
    Some(p) => {
      let b = p.basename()
      if b == "" {
        path
      } else {
        b
      }
    }
    None => path
  }
}

///|
/// `shared.thrift` → `shared`, the prefix its types take.
fn include_prefix(path : String) -> String {
  let parsed = Some(@globpath.FsPath::parse(path, flavor=@globpath.Windows)) catch {
    _ => None
  }
  match parsed {
    Some(p) => if p.ext() == "thrift" { p.stem() } else { p.basename() }
    None => basename(path)
  }
}

///|
fn join(dir : String, path : String) -> String {
  if dir == "" {
    return path
  }
  let parsed = Some(@globpath.FsPath::parse(path, flavor=@globpath.Windows)) catch {
    _ => None
  }
  match parsed {
    Some(rel) => {
      if rel.is_abs() {
        return path
      }
      let base = Some(@globpath.FsPath::parse(dir, flavor=@globpath.Windows)) catch {
        _ => None
      }
      match base {
        Some(b) => b.join(rel).to_posix_string()
        None => dir + "/" + path
      }
    }
    None => dir + "/" + path
  }
}

///|
fn capitalise(name : String) -> String {
  if name.length() == 0 {
    return name
  }
  let first = name.get_char(0).unwrap_or('a')
  first.to_ascii_uppercase().to_string() + name[1:name.length()].to_owned()
}

///|
/// The name a declaration takes in the output: prefixed files get `SharedPerson`, the
/// root file keeps `Person`.
fn global_name(prefix : String, name : String) -> String {
  if prefix == "" {
    name
  } else {
    capitalise(prefix) + capitalise(name)
  }
}

///|
fn all_upper(name : String) -> Bool {
  for i in 0..<name.length() {
    if name.get_char(i) is Some(c) && c.is_ascii_lowercase() {
      return false
    }
  }
  true
}

///|
/// MoonBit keeps lower case for values, so `MAX_AGE`, `max_age` and `MaxAge` are all
/// written `maxAge`: the words are kept and only the shape changes, which makes two
/// spellings of one name collide instead of quietly differing.
fn camel_case(name : String) -> String {
  if name.length() == 0 {
    return name
  }
  if !name.contains("_") && !all_upper(name) {
    let first = name.get_char(0).unwrap_or('a')
    return first.to_ascii_lowercase().to_string() +
      name[1:name.length()].to_owned()
  }
  let mut out = ""
  let mut word = 0
  let mut at_word_start = true
  for i in 0..<name.length() {
    let c = name.get_char(i).unwrap_or(' ')
    if c == '_' {
      at_word_start = true
      word = word + 1
    } else if at_word_start {
      out = out +
        (if word == 0 {
          c.to_ascii_lowercase().to_string()
        } else {
          c.to_ascii_uppercase().to_string()
        })
      at_word_start = false
    } else {
      out = out + c.to_ascii_lowercase().to_string()
    }
  }
  out
}

///|
/// A constant's name in the output, prefix included.
fn const_name(prefix : String, name : String) -> String {
  let value = camel_case(name)
  if prefix == "" {
    value
  } else {
    camel_case(prefix) + capitalise(value)
  }
}

///|
struct Linker {
  load : Loader
  // Resolved path → prefix, so a file included twice is read once.
  seen : Map[String, String]
  // Prefix → resolved path, so two files with the same basename are refused.
  prefix_path : Map[String, String]
  structs : Array[Struct]
  enums : Array[Enum]
  // Every `typedef`, by the name the output would give it.
  aliases : Map[String, TType]
  // Their names in the order the files declare them, so a broken one is named the same
  // way on every run.
  alias_order : Array[String]
  constants : Array[Constant]
  // The output name of each constant, so two that would land on one name are refused.
  const_names : Map[String, String]
  // Every service, by the name the output uses, so `extends` can find its base.
  all : Map[String, Service]
  // The services of the file being compiled — the ones that get emitted.
  root : Array[Service]
}

///|
fn Linker::rename_type(
  self : Linker,
  ty : TType,
  file : String,
  prefix : String,
  locals : Array[String],
  includes : Array[String],
) -> TType raise Refused {
  ignore(self)
  match ty {
    Named(name) =>
      if locals.contains(name) {
        Named(global_name(prefix, name))
      } else {
        match split_dot(name) {
          Some((qualifier, rest)) =>
            if includes.contains(qualifier) {
              Named(global_name(qualifier, rest))
            } else {
              refuse(
                file,
                0,
                "`\{name}`: no `include` in this file brings in `\{qualifier}`",
              )
            }
          None => Named(name)
        }
      }
    List(inner) => List(self.rename_type(inner, file, prefix, locals, includes))
    Set(inner) => Set(self.rename_type(inner, file, prefix, locals, includes))
    Map(key, value) =>
      Map(
        self.rename_type(key, file, prefix, locals, includes),
        self.rename_type(value, file, prefix, locals, includes),
      )
    _ => ty
  }
}

///|
/// A value's `Enum.VALUE` names the enum the same way a type does, so it takes the same
/// prefix; the containers around it are visited for that.
fn Linker::rename_value(
  self : Linker,
  value : ConstValue,
  file : String,
  prefix : String,
  locals : Array[String],
  includes : Array[String],
) -> ConstValue raise Refused {
  ignore(self)
  match value {
    CEnum(name, tag) =>
      match self.rename_type(Named(name), file, prefix, locals, includes) {
        Named(renamed) => CEnum(renamed, tag)
        _ => CEnum(name, tag)
      }
    CList(items) =>
      CList(
        items.map(v => self.rename_value(v, file, prefix, locals, includes)),
      )
    CMap(entries) =>
      CMap(
        entries.map(pair => {
          (
            self.rename_value(pair.0, file, prefix, locals, includes),
            self.rename_value(pair.1, file, prefix, locals, includes),
          )
        }),
      )
    _ => value
  }
}
