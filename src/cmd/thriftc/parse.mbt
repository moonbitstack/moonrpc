///|
struct Parser {
  file : String
  tokens : Array[(Token, Int32)]
  mut pos : Int32
}

///|
fn Parser::peek(self : Parser) -> Token {
  self.tokens[self.pos].0
}

///|
fn Parser::line(self : Parser) -> Int32 {
  self.tokens[self.pos].1
}

///|
fn Parser::at_end(self : Parser) -> Bool {
  self.peek() is TEof
}

///|
fn Parser::advance(self : Parser) -> Token {
  let token = self.peek()
  if self.pos < self.tokens.length() - 1 {
    self.pos = self.pos + 1
  }
  token
}

///|
fn Parser::eat(self : Parser, symbol : Char) -> Bool {
  if self.peek() is TSym(c) && c == symbol {
    ignore(self.advance())
    true
  } else {
    false
  }
}

///|
fn Parser::expect(self : Parser, symbol : Char) -> Unit raise Refused {
  if self.eat(symbol) {
    return
  }
  refuse(self.file, self.line(), "expected `\{symbol}`")
}

///|
fn Parser::expect_ident(self : Parser, what : String) -> String raise Refused {
  if self.peek() is TIdent(name) {
    ignore(self.advance())
    name
  } else {
    refuse(self.file, self.line(), "expected \{what}")
  }
}

///|
fn Parser::expect_num(self : Parser) -> Int32 raise Refused {
  if self.peek() is TNum(text) {
    ignore(self.advance())
    @string.parse_int(text[:]) catch {
      _ => refuse(self.file, self.line(), "`\{text}` is not a 32-bit number")
    }
  } else {
    refuse(self.file, self.line(), "expected a number")
  }
}

///|
/// Skip a `( ... )` annotation without reading it: key-value hints for other
/// generators do not change the code this one writes.
fn Parser::skip_annotation(self : Parser) -> Unit raise Refused {
  if !self.eat('(') {
    return
  }
  let mut depth = 1
  while depth > 0 {
    match self.advance() {
      TSym(c) =>
        if c == '(' {
          depth = depth + 1
        } else if c == ')' {
          depth = depth - 1
        }
      TEof => refuse(self.file, self.line(), "an annotation is not closed")
      _ => ()
    }
  }
}

///|
fn Parser::parse_type(self : Parser) -> TType raise Refused {
  let name = match self.peek() {
    TIdent(name) => {
      ignore(self.advance())
      name
    }
    _ => refuse(self.file, self.line(), "expected a type")
  }
  let ty = match name {
    "bool" => Bool
    "byte" | "i8" => Byte
    "i16" => I16
    "i32" => I32
    "i64" => I64
    "double" => Double
    "string" => Str
    "binary" => Binary
    "list" => {
      self.expect('<')
      let inner = self.parse_type()
      self.expect('>')
      List(inner)
    }
    "set" => {
      self.expect('<')
      let inner = self.parse_type()
      self.expect('>')
      Set(inner)
    }
    "map" => {
      self.expect('<')
      let key = self.parse_type()
      self.expect(',')
      let value = self.parse_type()
      self.expect('>')
      Map(key, value)
    }
    "void" => refuse(self.file, self.line(), "`void` is only a return type")
    other => Named(other)
  }
  self.skip_annotation()
  ty
}

///|
fn Parser::parse_struct(self : Parser, kind : DeclKind) -> Struct raise Refused {
  let what = match kind {
    PlainStruct => "a struct name"
    ExceptionDecl => "an exception name"
    UnionDecl => "a union name"
  }
  let name = self.expect_ident(what)
  self.expect('{')
  let fields : Array[Field] = []
  while !self.eat('}') {
    if self.peek() is TEof {
      refuse(self.file, self.line(), "`\{name}` is not closed")
    }
    let id = self.expect_num()
    self.expect(':')
    let mut optional = false
    if self.peek() is TIdent("optional") {
      optional = true
      ignore(self.advance())
    } else if self.peek() is TIdent("required") {
      ignore(self.advance())
    }
    let ty = self.parse_type()
    let field_name = self.expect_ident("a field name")
    self.skip_annotation()
    if self.eat('=') {
      refuse(
        self.file,
        self.line(),
        "a field default is not supported; `\{field_name}` has one",
      )
    }
    ignore(self.eat(',') || self.eat(';'))
    fields.push({ id, name: field_name, ty, optional, })
  }
  self.skip_annotation()
  { name, fields, kind, }
}

///|
fn Parser::parse_enum(self : Parser) -> Enum raise Refused {
  let name = self.expect_ident("an enum name")
  self.expect('{')
  let values : Array[(String, Int32)] = []
  let mut next = 0
  while !self.eat('}') {
    if self.peek() is TEof {
      refuse(self.file, self.line(), "`enum \{name}` is not closed")
    }
    let label = self.expect_ident("a value name")
    let value = if self.eat('=') { self.expect_num() } else { next }
    next = value + 1
    ignore(self.eat(',') || self.eat(';'))
    values.push((label, value))
  }
  self.skip_annotation()
  { name, values, }
}

///|
/// The `( id: Type name, ... )` a method's arguments and its `throws` clause both use.
fn Parser::parse_params(
  self : Parser,
  method_name : String,
) -> Array[Param] raise Refused {
  self.expect('(')
  let params : Array[Param] = []
  while !self.eat(')') {
    if self.peek() is TEof {
      refuse(self.file, self.line(), "`\{method_name}` is not closed")
    }
    let id = self.expect_num()
    self.expect(':')
    let ty = self.parse_type()
    let param_name = self.expect_ident("a parameter name")
    ignore(self.eat(',') || self.eat(';'))
    params.push({ id, name: param_name, ty, })
  }
  params
}

///|
fn Parser::parse_function(self : Parser) -> Function raise Refused {
  // `oneway` stands in front of the return type, which the IDL then requires to be `void`:
  // a call that reads no reply has nowhere to put a value.
  let oneway = self.peek() is TIdent("oneway")
  if oneway {
    ignore(self.advance())
  }
  let ret = if self.peek() is TIdent("void") {
    ignore(self.advance())
    None
  } else {
    Some(self.parse_type())
  }
  let name = self.expect_ident("a method name")
  let params = self.parse_params(name)
  let exceptions = if self.peek() is TIdent("throws") {
    ignore(self.advance())
    self.parse_params(name)
  } else {
    []
  }
  if oneway && ret is Some(_) {
    refuse(
      self.file,
      self.line(),
      "`oneway \{name}` has to return void: there is no reply to carry a value",
    )
  }
  if oneway && exceptions.length() > 0 {
    refuse(
      self.file,
      self.line(),
      "`oneway \{name}` cannot declare exceptions: there is no reply to carry one",
    )
  }
  ignore(self.eat(',') || self.eat(';'))
  { name, ret, params, exceptions, oneway, }
}
