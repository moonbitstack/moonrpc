///|
fn Parser::parse_service(self : Parser) -> Service raise Refused {
  let name = self.expect_ident("a service name")
  let mut base = None
  if self.peek() is TIdent("extends") {
    ignore(self.advance())
    base = Some(self.expect_ident("the service it extends"))
  }
  self.expect('{')
  let functions : Array[Function] = []
  while !self.eat('}') {
    if self.peek() is TEof {
      refuse(self.file, self.line(), "`service \{name}` is not closed")
    }
    functions.push(self.parse_function())
  }
  self.skip_annotation()
  { name, base, functions, }
}

///|
/// One value: a literal, a list, a map or struct body, or `Enum.VALUE`. Arithmetic and
/// references to other constants are not read, and are refused where they appear.
fn Parser::parse_value(self : Parser) -> ConstValue raise Refused {
  match self.peek() {
    TNum(text) => {
      ignore(self.advance())
      let value = @string.parse_int64(text[:]) catch {
        _ => refuse(self.file, self.line(), "`\{text}` is not a 64-bit number")
      }
      CInt(value)
    }
    TFloat(value) => {
      ignore(self.advance())
      CFloat(value)
    }
    TStr(text) => {
      ignore(self.advance())
      CStr(text)
    }
    TIdent(word) =>
      match word {
        "true" => {
          ignore(self.advance())
          CBool(true)
        }
        "false" => {
          ignore(self.advance())
          CBool(false)
        }
        _ => {
          ignore(self.advance())
          // `Mood.Happy` arrives as one word: a dot is part of an identifier here, which
          // is also how `shared.Person` is written.
          match split_dot(word) {
            Some((enum_name, tag)) => CEnum(enum_name, tag)
            None =>
              refuse(
                self.file,
                self.line(),
                "`\{word}` is not a value; a constant cannot name another constant",
              )
          }
        }
      }
    TSym('[') => {
      ignore(self.advance())
      let items : Array[ConstValue] = []
      while !self.eat(']') {
        if self.peek() is TEof {
          refuse(self.file, self.line(), "a list is not closed")
        }
        items.push(self.parse_value())
        ignore(self.eat(',') || self.eat(';'))
      }
      CList(items)
    }
    TSym('{') => {
      ignore(self.advance())
      let entries : Array[(ConstValue, ConstValue)] = []
      while !self.eat('}') {
        if self.peek() is TEof {
          refuse(self.file, self.line(), "a map or struct body is not closed")
        }
        let key = match self.peek() {
          TStr(text) => {
            ignore(self.advance())
            CStr(text)
          }
          // A struct body may write its field names without quotes.
          TIdent(word) => {
            ignore(self.advance())
            CStr(word)
          }
          _ => self.parse_value()
        }
        self.expect(':')
        entries.push((key, self.parse_value()))
        ignore(self.eat(',') || self.eat(';'))
      }
      CMap(entries)
    }
    _ => refuse(self.file, self.line(), "expected a value")
  }
}

///|
fn Parser::parse_constant(
  self : Parser,
  line : Int32,
) -> Constant raise Refused {
  let ty = self.parse_type()
  let name = self.expect_ident("a constant name")
  self.expect('=')
  let value = self.parse_value()
  self.skip_annotation()
  ignore(self.eat(',') || self.eat(';'))
  { name, ty, value, line, }
}

///|
fn Parser::parse_document(self : Parser) -> Document raise Refused {
  let structs : Array[Struct] = []
  let enums : Array[Enum] = []
  let services : Array[Service] = []
  let typedefs : Array[Typedef] = []
  let constants : Array[Constant] = []
  let includes : Array[String] = []
  while !self.at_end() {
    match self.peek() {
      TIdent("namespace") => {
        ignore(self.advance())
        ignore(self.expect_ident("a namespace scope"))
        if self.peek() is TStr(_) {
          ignore(self.advance())
        } else if self.peek() is TIdent(_) {
          ignore(self.advance())
        }
        ignore(self.eat(';'))
      }
      TIdent("include") => {
        ignore(self.advance())
        if self.peek() is TStr(path) {
          ignore(self.advance())
          includes.push(path)
        } else {
          refuse(self.file, self.line(), "`include` needs a quoted file")
        }
        ignore(self.eat(';'))
      }
      TIdent("cpp_include") => {
        ignore(self.advance())
        if self.peek() is TStr(_) {
          ignore(self.advance())
        }
        ignore(self.eat(';'))
      }
      TIdent("struct") => {
        ignore(self.advance())
        structs.push(self.parse_struct(PlainStruct))
      }
      TIdent("exception") => {
        ignore(self.advance())
        structs.push(self.parse_struct(ExceptionDecl))
      }
      TIdent("enum") => {
        ignore(self.advance())
        enums.push(self.parse_enum())
      }
      TIdent("service") => {
        ignore(self.advance())
        services.push(self.parse_service())
      }
      TIdent("typedef") => {
        ignore(self.advance())
        let ty = self.parse_type()
        let name = self.expect_ident("a typedef name")
        self.skip_annotation()
        ignore(self.eat(',') || self.eat(';'))
        typedefs.push({ name, ty, })
      }
      TIdent("const") => {
        let line = self.line()
        ignore(self.advance())
        constants.push(self.parse_constant(line))
      }
      TIdent("union") => {
        ignore(self.advance())
        structs.push(self.parse_struct(UnionDecl))
      }
      TIdent(other) =>
        refuse(
          self.file,
          self.line(),
          "`\{other}` is not something this compiler reads",
        )
      TSym(c) =>
        refuse(
          self.file,
          self.line(),
          "unexpected `\{c}` at the top level of the file",
        )
      _ =>
        refuse(
          self.file,
          self.line(),
          "unexpected end of an item at the top level",
        )
    }
  }
  { structs, enums, services, typedefs, constants, includes, }
}

///|
/// Parse one file. The includes it names are collected, not read: folding them in is
/// `link`, which is where a `shared.Person` gets its name in the output.
pub fn parse(file : String, source : String) -> Document raise Refused {
  let parser : Parser = { file, tokens: lex(file, source), pos: 0, }
  parser.parse_document()
}
