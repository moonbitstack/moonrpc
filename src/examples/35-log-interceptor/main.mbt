// Structured gRPC logging with @moonlog.Logger on both server and client
// interceptors.
//
//     moon run src/examples/35-log-interceptor --target native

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
async fn main {
  let sink : CaptureSink = { entries: [], }
  let hub = @moonlog.Hub::new(filter=@moonlog.Filter::at(@moonlog.debug))
  ignore(hub.add(@moonlog.Slot::new(sink, name="capture")))

  // Server log_interceptor
  let srv_logger = hub.logger("moonrpc.server")
  let srv_log = @server.log_interceptor(srv_logger)
  let info : @server.CallInfo = {
    path: "/echo.Echo/Say",
    client_streaming: false,
    server_streaming: false,
  }
  let ok_ctx = @stream.RpcContext::empty()
  ignore(srv_log(info, ok_ctx, [b"hi"], reqs => reqs))
  let warn_ctx = @stream.RpcContext::empty()
  warn_ctx.status_fail = Some((5, "not found"))
  ignore(srv_log(info, warn_ctx, [b"hi"], _ => []))

  // Client log_interceptor
  let cli_logger = hub.logger("moonrpc.client")
  let cli_log = @client.log_interceptor(cli_logger)
  let base : async (@client.Invocation) -> @client.CallReply = _ => {
    status: b"200",
    grpc_status: 13,
    grpc_message: "internal",
    headers: [],
    messages: [],
    trailers: [],
    committed: true,
    unprocessed: false,
  }
  ignore(
    @client.intercepted([cli_log], base)({
      path: "/echo.Echo/Say",
      requests: [b"hi"],
      metadata: [],
      timeout_millis: None,
      retry: None,
      wait_for_ready: false,
    }),
  )

  println("moonrpc 35-log-interceptor: logged \{sink.entries.length()} entries")
}
