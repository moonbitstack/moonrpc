// Zero-`moontel` observability hook and W3C Trace Context propagation.
//
// `moonrpc` intentionally does NOT depend on `moontel` (strict DAG rule).
// Downstream `moontel/rpc` implements `RpcObserver` to emit OTel spans/metrics.

///|
/// Parsed W3C `traceparent` + optional `tracestate` context carrier.
#derive(Eq, Debug)
pub(all) struct TraceContext {
  trace_id : String
  span_id : String
  flags : Byte
  tracestate : String?
}

///|
/// Construct a `TraceContext`.
pub fn TraceContext::new(
  trace_id : String,
  span_id : String,
  flags~ : Byte = b'\x01',
  tracestate~ : String? = None,
) -> TraceContext {
  { trace_id, span_id, flags, tracestate, }
}

///|
/// Whether the sampled bit (`0x01`) is set.
pub fn TraceContext::sampled(self : TraceContext) -> Bool {
  (self.flags.to_int() & 1) == 1
}

///|
/// Format the W3C `traceparent` header value (`00-<trace_id>-<span_id>-<flags>`).
pub fn TraceContext::to_traceparent(self : TraceContext) -> String {
  "00-" + self.trace_id + "-" + self.span_id + "-" + hex_byte(self.flags)
}

///|
/// Parse a W3C `traceparent` header value (version `00`, 32-hex trace id,
/// 16-hex span id, 2-hex flags). Returns `None` on malformed or all-zero IDs.
pub fn TraceContext::parse(
  traceparent : StringView,
  tracestate~ : String? = None,
) -> TraceContext? {
  let parts : Array[String] = []
  for part in traceparent.split("-") {
    parts.push(part.to_owned())
  }
  if parts.length() != 4 {
    return None
  }
  let ver = parts[0]
  let tid = parts[1].to_lower()
  let sid = parts[2].to_lower()
  let flg = parts[3].to_lower()
  if ver != "00" ||
    tid.length() != 32 ||
    sid.length() != 16 ||
    flg.length() != 2 {
    return None
  }
  if !is_lower_hex(tid) || !is_lower_hex(sid) || !is_lower_hex(flg) {
    return None
  }
  if is_all_zero(tid) || is_all_zero(sid) {
    return None
  }
  let f = (hex_val(flg[0].to_int().to_byte()) << 4) |
    hex_val(flg[1].to_int().to_byte())
  Some({ trace_id: tid, span_id: sid, flags: f.to_byte(), tracestate, })
}

///|
/// Extract W3C trace context from HTTP/2 / gRPC metadata headers.
pub fn extract_trace_context(headers : Array[@header.Header]) -> TraceContext? {
  let mut tp : String? = None
  let mut ts : String? = None
  for h in headers {
    let k = @utf8.decode_lossy(h.name[:]).to_lower()
    if k == "traceparent" {
      tp = Some(@utf8.decode_lossy(h.value[:]))
    } else if k == "tracestate" {
      ts = Some(@utf8.decode_lossy(h.value[:]))
    }
  }
  match tp {
    Some(v) => TraceContext::parse(v, tracestate=ts)
    None => None
  }
}

///|
/// Inject W3C `traceparent` (and optional `tracestate`) into metadata headers.
pub fn inject_trace_context(
  headers : Array[@header.Header],
  ctx : TraceContext,
) -> Unit {
  headers.push({
    name: b"traceparent",
    value: @utf8.encode(ctx.to_traceparent()),
  })
  match ctx.tracestate {
    Some(ts) => headers.push({ name: b"tracestate", value: @utf8.encode(ts), })
    None => ()
  }
}

///|
/// An RPC lifecycle event delivered to `RpcObserver`.
#derive(Eq, Debug)
pub(all) struct TraceEvent {
  method_path : String
  protocol : String
  is_client : Bool
  status : Status
  send_bytes : Int64
  recv_bytes : Int64
  duration_ms : Int64
  trace : TraceContext?
}

///|
/// Open observer trait implemented by telemetry adapters such as `moontel/rpc`.
pub(open) trait RpcObserver {
  fn on_start(
    Self,
    method_path : String,
    protocol : String,
    is_client : Bool,
    trace : TraceContext?,
  ) -> Unit
  fn on_end(Self, TraceEvent) -> Unit
}

///|
/// A no-op observer that discards all events.
pub struct NoopObserver {
  unit : Unit
}

///|
pub fn NoopObserver::new() -> NoopObserver {
  { unit: (), }
}

///|
pub impl RpcObserver for NoopObserver with fn on_start(
  _self,
  _method_path,
  _protocol,
  _is_client,
  _trace,
) {
  ()
}

///|
pub impl RpcObserver for NoopObserver with fn on_end(_self, _event) {
  ()
}

///|
fn is_lower_hex(s : String) -> Bool {
  for i = 0; i < s.length(); i = i + 1 {
    let c = s[i].to_int()
    let ok = (c >= '0'.to_int() && c <= '9'.to_int()) ||
      (c >= 'a'.to_int() && c <= 'f'.to_int())
    if !ok {
      return false
    }
  }
  true
}

///|
fn is_all_zero(s : String) -> Bool {
  for i = 0; i < s.length(); i = i + 1 {
    if s[i].to_int() != '0'.to_int() {
      return false
    }
  }
  true
}

///|
fn hex_val(b : Byte) -> Int32 {
  let c = b.to_int()
  if c >= '0'.to_int() && c <= '9'.to_int() {
    c - '0'.to_int()
  } else {
    c - 'a'.to_int() + 10
  }
}

///|
fn hex_byte(b : Byte) -> String {
  let digits = "0123456789abcdef"
  let v = b.to_int() & 0xff
  let hi = digits[(v >> 4) & 0xf]
  let lo = digits[v & 0xf]
  let buf = StringBuilder()
  buf.write_char(hi.to_int().unsafe_to_char())
  buf.write_char(lo.to_int().unsafe_to_char())
  buf.to_string()
}
