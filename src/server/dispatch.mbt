///|
/// Advance a stream after new frames: resolve its handler, route any newly
/// completed request messages to it (streaming replies flow out as they are
/// produced), finalize once the client half-closes, and emit whatever the send
/// windows now permit. Idempotent — safe to call after every frame.
fn H2Server::advance(
  self : H2Server,
  s : SrvStream,
) -> Array[@http2.Frame] raise @h2.Fault {
  if !s.headers_complete {
    return []
  }
  if !s.started {
    s.started = true
    match self.handlers.get(s.path) {
      Some(Bidi(factory)) => s.bidi = Some(factory(s.ctx))
      Some(_) => ()
      None => {
        s.trailers_only = true
        s.status_code = @wire.Status::code(Unimplemented)
        s.status_message = "method not found"
        s.response_ended = true
      }
    }
  }
  // The call ran out of time before this frame arrived, so whatever it carries is for a
  // call that is already over.
  if !s.trailers_sent && self.past_deadline(s) {
    return self.expire(s)
  }
  if !s.trailers_only {
    drain_messages(self, s, max=self.max_recv)
    // A compressed request under an encoding we do not decode ends the call with
    // UNIMPLEMENTED (gRPC's answer for an unsupported message-encoding), rather than
    // running the handler over misread bytes.
    if s.compressed_unsupported && !s.response_ended {
      s.trailers_only = true
      s.status_code = @wire.Status::code(Unimplemented)
      s.status_message = "grpc-encoding not supported; server accepts " +
        @wire.accept_encodings
      s.response_ended = true
      return self.produce(s)
    }
    // A request message longer than the receive cap ends the call rather than trusting
    // the declared length (gRPC's RESOURCE_EXHAUSTED for an over-size message).
    if s.oversize && !s.response_ended {
      s.trailers_only = true
      s.status_code = @wire.Status::code(ResourceExhausted)
      s.status_message = "received message larger than max"
      s.response_ended = true
      return self.produce(s)
    }
    match self.handlers.get(s.path) {
      Some(Bidi(_)) => {
        let batch : Array[Bytes] = []
        while s.bidi_processed < s.req_msgs.length() {
          batch.push(s.req_msgs[s.bidi_processed])
          s.bidi_processed = s.bidi_processed + 1
        }
        if batch.length() > 0 {
          for
            r in self.invoke(
              s.path,
              s.ctx,
              s.bidi,
              self.handlers[s.path],
              batch,
              all=false,
            ) {
            self.enqueue(s, r)
          }
        }
      }
      _ => ()
    }
    if s.end_stream_recv && !s.finalized {
      s.finalized = true
      self.finalize(s)
      // The handler had the whole call to itself and may have spent more of it than the
      // deadline allowed; its reply is no more sendable than one produced after a tick.
      if self.past_deadline(s) {
        return self.expire(s)
      }
    }
  }
  self.produce(s)
}

///|
/// Append a reply message to the stream's outbound buffer, length-prefixed, and
/// mark that a normal response has begun (so its initial HEADERS get sent).
fn H2Server::enqueue(self : H2Server, s : SrvStream, msg : Bytes) -> Unit {
  if msg.length() > self.max_send {
    // A reply too large to send is the call's own failure: answering with it would break
    // the caller's own limit, and truncating it would be a lie.
    if !s.headers_sent {
      s.trailers_only = true
      s.status_code = @wire.Status::code(ResourceExhausted)
      s.status_message = "response larger than max"
    }
    s.started_response = true
    s.response_ended = true
    return
  }
  if !s.stats_header {
    match self.stats {
      Some(h) => (h.rpc)(@wire.RpcStats::OutHeader(metadata=s.ctx.resp_headers))
      None => ()
    }
    s.stats_header = true
  }
  match self.stats {
    Some(h) => (h.rpc)(@wire.RpcStats::OutPayload(length=msg.length()))
    None => ()
  }
  match s.resp_encoding {
    @wire.Encoding::Identity => s.out = s.out + @wire.encode_message(msg)
    encoding => {
      // The compression flag on the frame is what tells the caller this body is
      // compressed; the encoding itself was named once, in the response headers.
      let body = encoding.encode(msg[:])
      s.out = s.out + @wire.encode_message(body, compressed=true)
    }
  }
  s.started_response = true
}

///|
/// Run a call's handler through the interceptor chain and hand back its replies. A
/// bidirectional call's messages arrive over time, so `all` says whether this is the
/// half-close batch — the one where the other three kinds, and a bidi handler's `on_end`,
/// produce their answers — and a bidi batch that is not collects its replies as it goes.
fn H2Server::invoke(
  self : H2Server,
  path : String,
  ctx : @stream.RpcContext,
  bidi : @stream.BidiHandler?,
  handler : @stream.Handler,
  requests : Array[Bytes],
  all~ : Bool,
) -> Array[Bytes] {
  let info = handler.info(path)
  match handler {
    Unary(h) =>
      if all {
        self.intercepted(info, ctx, requests, reqs => {
          let request = if reqs.length() > 0 { reqs[0] } else { b"" }
          [h(ctx, request)]
        })
      } else {
        []
      }
    ServerStreaming(h) =>
      if all {
        self.intercepted(info, ctx, requests, reqs => {
          let request = if reqs.length() > 0 { reqs[0] } else { b"" }
          h(ctx, request)
        })
      } else {
        []
      }
    ClientStreaming(h) =>
      if all {
        self.intercepted(info, ctx, requests, reqs => [h(ctx, reqs)])
      } else {
        []
      }
    Bidi(_) =>
      match bidi {
        Some(bh) =>
          self.intercepted(info, ctx, requests, reqs => {
            let out : Array[Bytes] = []
            for m in reqs {
              for r in (bh.on_message)(m) {
                out.push(r)
              }
            }
            if all {
              for r in (bh.on_end)() {
                out.push(r)
              }
            }
            out
          })
        None => []
      }
    // A pushed handler answers through the responder it is given, not with a return
    // value, so it never comes through here.
    Pushed(_) => []
  }
}

///|
/// Hand a finished call to the driver instead of running it here. The engine is pure and
/// synchronous, so it cannot await a handler — and running one inline is what holds up
/// every other stream on the connection. A concurrent server queues the call, the driver
/// runs it on a task of its own, and the replies come back through `push` and `end`.
fn H2Server::queue(self : H2Server, s : SrvStream) -> Unit {
  let handler = match self.handlers.get(s.path) {
    Some(handler) => handler
    None => return
  }
  let path = s.path
  let ctx = s.ctx
  let bidi = s.bidi
  let requests : Array[Bytes] = []
  for i = s.bidi_processed; i < s.req_msgs.length(); i = i + 1 {
    requests.push(s.req_msgs[i])
  }
  let run : async (@stream.RpcContext, Array[Bytes], @stream.Responder) -> Unit = (
    ctx,
    messages,
    out,
  ) => {
    match handler {
      Pushed(h) => h(ctx, messages, out)
      _ => {
        let replies = self.invoke(path, ctx, bidi, handler, messages, all=true)
        // A handler that ended the call through its context sends no body: the status is
        // the whole response, and pushing a reply first would commit the call.
        if ctx.status_fail is None && replies.length() > 0 {
          (out.send)(replies)
        }
        (out.finish)()
      }
    }
  }
  self.calls.push({ id: s.id, ctx, requests, run, })
}

///|
/// Run the resolved handler at half-close, enqueue its reply message(s), and mark
/// the response body complete so the trailers follow once the body drains. A concurrent
/// server queues the call for the driver instead, and the stream stays open until the
/// driver's answer comes back through `push` and `end`.
fn H2Server::finalize(self : H2Server, s : SrvStream) -> Unit {
  match self.handlers.get(s.path) {
    Some(@stream.Pushed(_)) =>
      if self.concurrent {
        self.queue(s)
        return
      } else {
        // No driver to await it: answering UNIMPLEMENTED is honest, where running it
        // inline would hold the connection until the handler chose to finish.
        s.trailers_only = true
        s.status_code = @wire.Status::code(Unimplemented)
        s.status_message = "a pushed handler needs a concurrent server"
        s.started_response = true
        s.response_ended = true
        return
      }
    Some(@stream.Bidi(_) as handler) => {
      // A bidirectional call is answered by a live object as its messages arrive, so it
      // stays on the engine's own thread even when everything else is dispatched: there
      // is no request-stream abstraction to hand a task. It has already answered what
      // arrived before the half-close, so only the last batch is left, plus `on_end`.
      let rest : Array[Bytes] = []
      for i = s.bidi_processed; i < s.req_msgs.length(); i = i + 1 {
        rest.push(s.req_msgs[i])
      }
      s.bidi_processed = s.req_msgs.length()
      self.deliver(
        s,
        self.invoke(s.path, s.ctx, s.bidi, handler, rest, all=true),
      )
    }
    Some(handler) =>
      if self.concurrent {
        self.queue(s)
        return
      } else {
        self.deliver(
          s,
          self.invoke(s.path, s.ctx, s.bidi, handler, s.req_msgs, all=true),
        )
      }
    None => ()
  }
  s.started_response = true
  s.response_ended = true
}

///|
/// Enqueue a handler's reply messages, unless the handler ended the call with a
/// non-OK status via `ctx.fail` — then set that status and drop the replies (a
/// non-OK gRPC response carries no message body).
fn H2Server::deliver(
  self : H2Server,
  s : SrvStream,
  replies : Array[Bytes],
) -> Unit {
  match s.ctx.status_fail {
    Some((code, message)) => {
      s.status_code = code
      s.status_message = message
      // Nothing has been written yet ⇒ trailers-only; otherwise the status rides
      // the closing trailers after whatever was already sent.
      if !s.started_response {
        s.trailers_only = true
      }
    }
    None =>
      for r in replies {
        self.enqueue(s, r)
      }
  }
}

///|
/// Encode a header block, first telling the peer about a dynamic table size it asked for:
/// HPACK lets an encoder shrink its table, but only if the next block says so before the
/// table is used, or the decoder's table and ours disagree for good (RFC 7541 §6.3).
fn H2Server::encode_block(
  self : H2Server,
  headers : Array[@header.Header],
) -> Bytes {
  let lead = match self.size_update {
    Some(n) => {
      self.size_update = None
      @hpack.size_update(n)
    }
    None => b""
  }
  lead + self.encoder.encode(headers)
}
