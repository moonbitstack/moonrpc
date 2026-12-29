// The Thrift IDL compiler: a .thrift file in, the MoonBit types, their codecs, and
// the service's registration and client out. The subset it reads is the one this
// library can carry — struct, union, enum, exception, typedef, const and service over
// the primitive types, lists, sets and maps. Anything else is refused with the line it
// came from, rather than silently dropped.

///|
pub(all) suberror Refused {
  Bad(file~ : String, line~ : Int32, msg~ : String)
}

///|
pub impl Show for Refused with fn output(self, logger) {
  match self {
    Bad(file~, line~, msg~) => logger.write_string("\{file}:\{line}: \{msg}")
  }
}

///|
pub extend Refused with Show::{to_string, output}

///|
fn[T] refuse(file : String, line : Int32, msg : String) -> T raise Refused {
  raise Bad(file~, line~, msg~)
}

// ---------------------------------------------------------------- the types

///|
/// One Thrift value type, as the IDL spells it.
pub(all) enum TType {
  Bool
  Byte
  I16
  I32
  I64
  Double
  Str
  Binary
  List(TType)
  Set(TType)
  Map(TType, TType)
  Named(String)
}

///|
pub(all) struct Field {
  id : Int32
  name : String
  ty : TType
  optional : Bool
}

///|
/// What a declared field list is. An `exception` is a struct on the wire; the
/// difference is in a service's signature, where a `throws` clause names one.
pub(all) enum DeclKind {
  PlainStruct
  ExceptionDecl
  UnionDecl
}

///|
pub(all) struct Struct {
  name : String
  fields : Array[Field]
  kind : DeclKind
}

///|
pub(all) struct Enum {
  name : String
  values : Array[(String, Int32)]
}

///|
pub(all) struct Param {
  id : Int32
  name : String
  ty : TType
}

///|
pub(all) struct Function {
  name : String
  ret : TType?
  params : Array[Param]
  // The `throws` clause: the exceptions this method may answer instead of a value.
  exceptions : Array[Param]
  // `oneway`: the call is sent and nothing comes back, so the method has to return void and
  // may not declare exceptions.
  oneway : Bool
}

///|
pub(all) struct Service {
  name : String
  base : String?
  functions : Array[Function]
}

///|
/// Another name for a type. It is substituted where it is used, so no alias reaches
/// the generated code — the wire does not carry one either.
pub(all) struct Typedef {
  name : String
  ty : TType
}

///|
/// A value written in the IDL. `CRecord` is not a separate case from `CMap`: `{ ... }`
/// is the same syntax for a map and for a struct, and the declared type decides which of
/// the two it is.
pub(all) enum ConstValue {
  CBool(Bool)
  CInt(Int64)
  CFloat(Double)
  CStr(String)
  CList(Array[ConstValue])
  CMap(Array[(ConstValue, ConstValue)])
  // `Mood.Happy`: the enum it belongs to, and the value.
  CEnum(String, String)
}

///|
pub(all) struct Constant {
  name : String
  ty : TType
  value : ConstValue
  line : Int32
}

///|
pub(all) struct Document {
  structs : Array[Struct]
  enums : Array[Enum]
  services : Array[Service]
  typedefs : Array[Typedef]
  constants : Array[Constant]
  // The files this one includes, as written.
  includes : Array[String]
}

// ---------------------------------------------------------------- the lexer

///|
pub(all) enum Token {
  TIdent(String)
  TStr(String)
  // A number's text, so a 64-bit constant is not squeezed into a field id's width.
  TNum(String)
  TFloat(Double)
  TSym(Char)
  TEof
}

///|
fn is_ident_start(c : Char) -> Bool {
  c.is_ascii_alphabetic() || c == '_'
}

///|
fn is_ident_body(c : Char) -> Bool {
  c.is_ascii_alphabetic() || c.is_ascii_digit() || c == '_' || c == '.'
}

///|
fn is_hex(c : Char) -> Bool {
  c.is_ascii_digit() || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

///|
fn lex(file : String, source : String) -> Array[(Token, Int32)] raise Refused {
  let out : Array[(Token, Int32)] = []
  let n = source.length()
  let mut i = 0
  let mut line = 1
  while i < n {
    let c = source.get_char(i).unwrap_or(' ')
    let next = source.get_char(i + 1)
    if c == '\n' {
      line = line + 1
      i = i + 1
    } else if c.is_ascii_whitespace() {
      i = i + 1
    } else if c == '/' && next == Some('/') {
      while i < n && source.get_char(i) != Some('\n') {
        i = i + 1
      }
    } else if c == '#' {
      while i < n && source.get_char(i) != Some('\n') {
        i = i + 1
      }
    } else if c == '/' && next == Some('*') {
      i = i + 2
      while i < n &&
            !(source.get_char(i) == Some('*') &&
            source.get_char(i + 1) == Some('/')) {
        if source.get_char(i) == Some('\n') {
          line = line + 1
        }
        i = i + 1
      }
      i = i + 2
    } else if is_ident_start(c) {
      let start = i
      while i < n && source.get_char(i) is Some(d) && is_ident_body(d) {
        i = i + 1
      }
      out.push((TIdent(source[start:i].to_owned()), line))
    } else if c.is_ascii_digit() || c == '-' {
      let start = i
      if c == '-' {
        i = i + 1
      }
      if source.get_char(i) == Some('0') &&
        (
          source.get_char(i + 1) == Some('x') ||
          source.get_char(i + 1) == Some('X')
        ) {
        i = i + 2
        while i < n && source.get_char(i) is Some(d) && is_hex(d) {
          i = i + 1
        }
        out.push((TNum(source[start:i].to_owned()), line))
      } else {
        while i < n && source.get_char(i) is Some(d) && d.is_ascii_digit() {
          i = i + 1
        }
        let mut float = false
        if source.get_char(i) == Some('.') &&
          source.get_char(i + 1) is Some(d) &&
          d.is_ascii_digit() {
          float = true
          i = i + 1
          while i < n && source.get_char(i) is Some(d) && d.is_ascii_digit() {
            i = i + 1
          }
        }
        if source.get_char(i) == Some('e') || source.get_char(i) == Some('E') {
          float = true
          i = i + 1
          if source.get_char(i) == Some('+') || source.get_char(i) == Some('-') {
            i = i + 1
          }
          while i < n && source.get_char(i) is Some(d) && d.is_ascii_digit() {
            i = i + 1
          }
        }
        let text = source[start:i].to_owned()
        if float {
          let value = @string.parse_double(text[:]) catch {
            _ => refuse(file, line, "`\{text}` is not a number")
          }
          out.push((TFloat(value), line))
        } else {
          out.push((TNum(text), line))
        }
      }
    } else if c == '"' || c == '\'' {
      let quote = c
      let mut text = ""
      i = i + 1
      while i < n && source.get_char(i) != Some(quote) {
        let ch = source.get_char(i).unwrap_or(' ')
        if ch == '\\' {
          // Keep the escapes a constant will need back: the renderer writes its own.
          let escaped = source.get_char(i + 1).unwrap_or(' ')
          text = text +
            (match escaped {
              'n' => "\n"
              't' => "\t"
              'r' => "\r"
              _ => escaped.to_string()
            })
          i = i + 2
        } else {
          text = text + ch.to_string()
          i = i + 1
        }
      }
      i = i + 1
      out.push((TStr(text), line))
    } else if c == '<' || c == '>' {
      out.push((TSym(c), line))
      i = i + 1
    } else if c.is_ascii_graphic() {
      out.push((TSym(c), line))
      i = i + 1
    } else {
      refuse(file, line, "unexpected character in the file")
    }
  }
  out.push((TEof, line))
  out
}

// ---------------------------------------------------------------- the parser
