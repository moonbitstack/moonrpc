///|
/// The status and message an error a typed handler raised is answered with:
/// a `StatusError` keeps its own, anything else is `UNKNOWN`, as in grpc-go.
fn status_of(e : Error) -> (Int32, String) {
  match e {
    @wire.StatusError(status, message) => (status.code(), message)
    e => (@wire.Status::Unknown.code(), e.to_string())
  }
}

///|
/// Decode `body` into a fresh message using `codec`, or fail the call with
/// `INTERNAL` as grpc-go answers an unmarshalling error.
fn[I : @mpreflect.Message + @mpreflect.Fresh] decode_req(
  ctx : @stream.RpcContext,
  template : I,
  body : Bytes,
  codec : &Codec,
) -> I? {
  let input = @mpreflect.Fresh::fresh(template)
  codec.decode(body[:], input) catch {
    e => {
      ctx.fail(
        @wire.Status::Internal.code(),
        "grpc: error unmarshalling request: \{e}",
      )
      return None
    }
  }
  Some(input)
}

///|
/// Encode a reply message using `codec`, failing the call on error.
fn[O : @mpreflect.Message] encode_resp(
  ctx : @stream.RpcContext,
  output : O,
  codec : &Codec,
) -> Bytes? {
  Some(codec.encode(output)) catch {
    e => {
      let (code, message) = status_of(e)
      ctx.fail(code, message)
      None
    }
  }
}

///|
/// A unary handler over `moonproto/reflect` messages.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] unary(
  template : I,
  f : (@stream.RpcContext, I) -> O raise,
  codec~ : &Codec = proto_codec,
) -> @stream.Handler {
  Unary((ctx, body) => {
    guard decode_req(ctx, template, body, codec) is Some(input) else {
      return b""
    }
    let output = f(ctx, input) catch {
      e => {
        let (code, message) = status_of(e)
        ctx.fail(code, message)
        return b""
      }
    }
    match encode_resp(ctx, output, codec) {
      Some(bytes) => bytes
      None => b""
    }
  })
}

///|
/// A server-streaming handler over `moonproto/reflect` messages.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] server_streaming(
  template : I,
  f : (@stream.RpcContext, I) -> Array[O] raise,
  codec~ : &Codec = proto_codec,
) -> @stream.Handler {
  ServerStreaming((ctx, body) => {
    guard decode_req(ctx, template, body, codec) is Some(input) else {
      return []
    }
    let outputs = f(ctx, input) catch {
      e => {
        let (code, message) = status_of(e)
        ctx.fail(code, message)
        return []
      }
    }
    let out : Array[Bytes] = []
    for item in outputs {
      guard encode_resp(ctx, item, codec) is Some(bytes) else { return [] }
      out.push(bytes)
    }
    out
  })
}

///|
/// A client-streaming handler over `moonproto/reflect` messages.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] client_streaming(
  template : I,
  f : (@stream.RpcContext, Array[I]) -> O raise,
  codec~ : &Codec = proto_codec,
) -> @stream.Handler {
  ClientStreaming((ctx, bodies) => {
    let inputs : Array[I] = []
    for body in bodies {
      guard decode_req(ctx, template, body, codec) is Some(input) else {
        return b""
      }
      inputs.push(input)
    }
    let output = f(ctx, inputs) catch {
      e => {
        let (code, message) = status_of(e)
        ctx.fail(code, message)
        return b""
      }
    }
    match encode_resp(ctx, output, codec) {
      Some(bytes) => bytes
      None => b""
    }
  })
}

///|
/// A bidirectional-streaming handler over `moonproto/reflect` messages that
/// answers once the client half-closes.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] bidi(
  template : I,
  f : (@stream.RpcContext, Array[I]) -> Array[O] raise,
  codec~ : &Codec = proto_codec,
) -> @stream.Handler {
  Bidi(ctx => {
    let inputs : Array[I] = []
    let mut broken = false
    {
      on_message: body => {
        if !broken {
          match decode_req(ctx, template, body, codec) {
            Some(input) => inputs.push(input)
            None => broken = true
          }
        }
        []
      },
      on_end: () => {
        if broken {
          return []
        }
        let outputs = f(ctx, inputs) catch {
          e => {
            let (code, message) = status_of(e)
            ctx.fail(code, message)
            return []
          }
        }
        let out : Array[Bytes] = []
        for item in outputs {
          guard encode_resp(ctx, item, codec) is Some(bytes) else { return [] }
          out.push(bytes)
        }
        out
      },
    }
  })
}

///|
/// A bidirectional-streaming handler over `moonproto/reflect` messages that
/// answers as each request arrives.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] bidi_each(
  template : I,
  f : (@stream.RpcContext, I) -> Array[O] raise,
  end? : (@stream.RpcContext) -> Array[O] raise,
  codec~ : &Codec = proto_codec,
) -> @stream.Handler {
  Bidi(ctx => {
    let mut broken = false
    let answer = (replies : () -> Array[O] raise) => {
      if broken {
        return []
      }
      let outputs = replies() catch {
        e => {
          broken = true
          let (code, message) = status_of(e)
          ctx.fail(code, message)
          return []
        }
      }
      let out : Array[Bytes] = []
      for item in outputs {
        match encode_resp(ctx, item, codec) {
          Some(bytes) => out.push(bytes)
          None => {
            broken = true
            return []
          }
        }
      }
      out
    }
    {
      on_message: body => {
        if broken {
          return []
        }
        match decode_req(ctx, template, body, codec) {
          Some(input) => answer(() => f(ctx, input))
          None => {
            broken = true
            []
          }
        }
      },
      on_end: () => {
        match end {
          Some(g) => answer(() => g(ctx))
          None => []
        }
      },
    }
  })
}
