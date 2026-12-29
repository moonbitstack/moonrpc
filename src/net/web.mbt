// Cross-target gRPC-Web caller backed by `@moonfetch.HttpTransport`.
// Works identically on native, wasm, wasm-gc, and js when supplied an
// appropriate `@moonfetch.HttpTransport`.

///|
/// Async gRPC-Web caller over any `@moonfetch.HttpTransport`.
pub struct WebCaller {
  transport : &@moonfetch.HttpTransport
  base_url : String
  format : @web.WebFormat
}

///|
pub fn WebCaller::new(
  transport : &@moonfetch.HttpTransport,
  base_url : String,
  format~ : @web.WebFormat = @web.WebFormat::Proto,
) -> WebCaller {
  { transport, base_url, format, }
}

///|
pub impl @client.Caller for WebCaller with fn invoke(
  self,
  path,
  requests,
  metadata,
  timeout_ms,
  _retry,
) {
  let headers : Array[(String, String)] = [
    ("content-type", self.format.content_type()),
    ("x-grpc-web", "1"),
  ]
  for h in metadata {
    headers.push(
      (@utf8.decode_lossy(h.name[:]), @utf8.decode_lossy(h.value[:])),
    )
  }
  if timeout_ms is Some(ms) {
    headers.push(("grpc-timeout", @wire.format_timeout_ms(ms.to_int64())))
  }
  let body = @web.encode_request(requests, self.format)
  let http_req = @moonfetch.Request::new(
    @http_method.Method::Post,
    self.base_url + path,
    headers~,
    body=@moonfetch.Body::Bytes(body),
  )
  let resp = self.transport.round_trip(http_req)
  @web.decode_reply(resp.body, self.format).to_call_reply()
}
