// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv struct CaptureSink {
  entries : Array[@moonlog.Entry]
}

///|
impl @moonlog.Sink for CaptureSink with fn write(self, entry) {
  self.entries.push(entry)
  Ok(())
}

///|
test "server log_interceptor logs info, warn, and error by grpc_status" {
  let sink : CaptureSink = { entries: [], }
  let hub = @moonlog.Hub::new(filter=@moonlog.Filter::at(@moonlog.debug))
  ignore(hub.add(@moonlog.Slot::new(sink, name="capture")))
  let logger = hub.logger("moonrpc.server")
  let interceptor = log_interceptor(logger)

  let ok_ctx = @stream.RpcContext::empty()
  let info : CallInfo = {
    path: "/echo.Echo/Say",
    client_streaming: false,
    server_streaming: false,
  }
  let ok_replies = interceptor(info, ok_ctx, [b"req"], reqs => reqs)
  assert_eq(ok_replies, [b"req"])

  let warn_ctx = @stream.RpcContext::empty()
  warn_ctx.status_fail = Some((5, "not found"))
  ignore(interceptor(info, warn_ctx, [b"req"], _ => []))

  let err_ctx = @stream.RpcContext::empty()
  err_ctx.status_fail = Some((13, "internal boom"))
  ignore(interceptor(info, err_ctx, [], _ => []))

  assert_eq(sink.entries.length(), 3)
  assert_true(sink.entries[0].record.level == @moonlog.info)
  assert_eq(sink.entries[0].record.msg, "rpc.server")
  assert_true(sink.entries[1].record.level == @moonlog.warn)
  assert_true(sink.entries[2].record.level == @moonlog.error)
}
