// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Build a client [`Interceptor`] that emits one structured `moonlog` record per
/// call with `path`, `grpc_status`, `messages`, `committed`, `unprocessed`, and
/// `grpc_message` when non-empty. Logs `info` for OK (`0`), `error` for transport
/// / `INTERNAL` / `UNAVAILABLE` / `DATA_LOSS` (`< 0` or `>= 13`), and `warn`
/// otherwise.
pub fn log_interceptor(logger : @moonlog.Logger) -> Interceptor {
  (invocation, next) => {
    let reply = next(invocation)
    let fields : Array[(String, @moonlog.Value)] = [
      ("path", @moonlog.Value::Str(invocation.path)),
      ("grpc_status", @moonlog.Value::Int(reply.grpc_status.to_int64())),
      ("messages", @moonlog.Value::Int(reply.messages.length().to_int64())),
      ("committed", @moonlog.Value::Bool(reply.committed)),
      ("unprocessed", @moonlog.Value::Bool(reply.unprocessed)),
    ]
    if reply.grpc_message != "" {
      fields.push(("grpc_message", @moonlog.Value::Str(reply.grpc_message)))
    }
    if reply.grpc_status == 0 {
      logger.info("rpc.client", fields~)
    } else if reply.grpc_status < 0 || reply.grpc_status >= 13 {
      logger.error("rpc.client", fields~)
    } else {
      logger.warn("rpc.client", fields~)
    }
    reply
  }
}
