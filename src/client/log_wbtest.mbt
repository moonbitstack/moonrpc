// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv struct ClientCaptureSink {
  entries : Array[@moonlog.Entry]
}

///|
impl @moonlog.Sink for ClientCaptureSink with fn write(self, entry) {
  self.entries.push(entry)
  Ok(())
}

///|
async test "client log_interceptor logs info, warn, and error by grpc_status" {
  let sink : ClientCaptureSink = { entries: [], }
  let hub = @moonlog.Hub::new(filter=@moonlog.Filter::at(@moonlog.debug))
  ignore(hub.add(@moonlog.Slot::new(sink, name="capture")))
  let logger = hub.logger("moonrpc.client")

  let make_call = (status : Int32, msg : String) => {
    let base : async (Invocation) -> CallReply = _ => {
      status: b"200",
      grpc_status: status,
      grpc_message: msg,
      headers: [],
      messages: [b"ok"],
      trailers: [],
      committed: true,
      unprocessed: false,
    }
    intercepted([log_interceptor(logger)], base)({
      path: "/echo.Echo/Say",
      requests: [b"hi"],
      metadata: [],
      timeout_millis: None,
      retry: None,
      wait_for_ready: false,
    })
  }

  let r0 = make_call(0, "")
  assert_eq(r0.grpc_status, 0)
  let r5 = make_call(5, "missing")
  assert_eq(r5.grpc_status, 5)
  let r13 = make_call(13, "internal")
  assert_eq(r13.grpc_status, 13)

  assert_eq(sink.entries.length(), 3)
  assert_true(sink.entries[0].record.level == @moonlog.info)
  assert_eq(sink.entries[0].record.msg, "rpc.client")
  assert_true(sink.entries[1].record.level == @moonlog.warn)
  assert_true(sink.entries[2].record.level == @moonlog.error)
}
