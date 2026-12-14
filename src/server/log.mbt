// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Build a server [`Interceptor`] that emits one structured `moonlog` record per
/// call with `path`, streaming flags, message counts, and `grpc_status`.
/// Non-OK `RpcContext::status_fail` codes log at `warn` (or `error` for codes
/// `< 0` or `>= 13`).
pub fn log_interceptor(logger : @moonlog.Logger) -> Interceptor {
  (info, ctx, requests, next) => {
    let replies = next(requests)
    let fields : Array[(String, @moonlog.Value)] = [
      ("path", @moonlog.Value::Str(info.path)),
      ("client_streaming", @moonlog.Value::Bool(info.client_streaming)),
      ("server_streaming", @moonlog.Value::Bool(info.server_streaming)),
      ("requests", @moonlog.Value::Int(requests.length().to_int64())),
      ("replies", @moonlog.Value::Int(replies.length().to_int64())),
    ]
    match ctx.status_fail {
      None => {
        fields.push(("grpc_status", @moonlog.Value::Int(0L)))
        logger.info("rpc.server", fields~)
      }
      Some((code, msg)) => {
        fields.push(("grpc_status", @moonlog.Value::Int(code.to_int64())))
        if msg != "" {
          fields.push(("grpc_message", @moonlog.Value::Str(msg)))
        }
        if code < 0 || code >= 13 {
          logger.error("rpc.server", fields~)
        } else {
          logger.warn("rpc.server", fields~)
        }
      }
    }
    replies
  }
}
