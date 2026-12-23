///|
fn[I : @mpreflect.Message + @mpreflect.Fresh] decode_reflect(
  ctx : @stream.RpcContext,
  template : I,
  body : Bytes,
) -> I? {
  let input = @mpreflect.Fresh::fresh(template)
  @mpproto.decode(body[:], input) catch {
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
fn[O : @mpreflect.Message] encode_reflect(
  ctx : @stream.RpcContext,
  output : O,
) -> Bytes? {
  Some(@mpproto.encode(output)) catch {
    e => {
      let (code, message) = status_of(e)
      ctx.fail(code, message)
      None
    }
  }
}

///|
/// A unary handler backed by `moonproto/reflect` messages.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] unary_reflect(
  template : I,
  f : (@stream.RpcContext, I) -> O raise,
) -> @stream.Handler {
  Unary((ctx, body) => {
    guard decode_reflect(ctx, template, body) is Some(input) else { return b"" }
    let output = f(ctx, input) catch {
      e => {
        let (code, message) = status_of(e)
        ctx.fail(code, message)
        return b""
      }
    }
    match encode_reflect(ctx, output) {
      Some(bytes) => bytes
      None => b""
    }
  })
}

///|
/// A server-streaming handler backed by `moonproto/reflect` messages.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] server_streaming_reflect(
  template : I,
  f : (@stream.RpcContext, I) -> Array[O] raise,
) -> @stream.Handler {
  ServerStreaming((ctx, body) => {
    guard decode_reflect(ctx, template, body) is Some(input) else { return [] }
    let outputs = f(ctx, input) catch {
      e => {
        let (code, message) = status_of(e)
        ctx.fail(code, message)
        return []
      }
    }
    let out : Array[Bytes] = []
    for item in outputs {
      guard encode_reflect(ctx, item) is Some(bytes) else { return [] }
      out.push(bytes)
    }
    out
  })
}

///|
/// A client-streaming handler backed by `moonproto/reflect` messages.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] client_streaming_reflect(
  template : I,
  f : (@stream.RpcContext, Array[I]) -> O raise,
) -> @stream.Handler {
  ClientStreaming((ctx, bodies) => {
    let inputs : Array[I] = []
    for body in bodies {
      guard decode_reflect(ctx, template, body) is Some(input) else {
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
    match encode_reflect(ctx, output) {
      Some(bytes) => bytes
      None => b""
    }
  })
}

///|
/// A bidirectional-streaming handler backed by `moonproto/reflect` messages
/// that replies once the client half-closes.
pub fn[I : @mpreflect.Message + @mpreflect.Fresh, O : @mpreflect.Message] bidi_reflect(
  template : I,
  f : (@stream.RpcContext, Array[I]) -> Array[O] raise,
) -> @stream.Handler {
  Bidi(ctx => {
    let inputs : Array[I] = []
    let mut broken = false
    {
      on_message: body => {
        if !broken {
          match decode_reflect(ctx, template, body) {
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
          guard encode_reflect(ctx, item) is Some(bytes) else { return [] }
          out.push(bytes)
        }
        out
      },
    }
  })
}
