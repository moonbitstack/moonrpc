// The standard `grpc.health.v1.Health` service (Check + Watch), backed by the
// generated `moonproto` messages in `src/gen/health.g.mbt`.

///|
/// The `grpc.health.v1.HealthCheckResponse.ServingStatus` enum.
#derive(Eq)
pub(all) enum ServingStatus {
  StatusUnknown
  Serving
  NotServing
  ServiceUnknown
}

///|
/// The wire value of a serving status (the protobuf enum number).
pub fn ServingStatus::code(self : ServingStatus) -> Int32 {
  match self {
    StatusUnknown => 0
    Serving => 1
    NotServing => 2
    ServiceUnknown => 3
  }
}

///|
/// The serving status for a protobuf enum number; out-of-range numbers read as
/// `StatusUnknown`.
pub fn ServingStatus::of(n : Int32) -> ServingStatus {
  match n {
    1 => Serving
    2 => NotServing
    3 => ServiceUnknown
    _ => StatusUnknown
  }
}

///|
/// Encode a `HealthCheckRequest`. An empty service name encodes to the empty
/// message, the wire form of the overall-server check.
pub fn encode_health_request(service : Bytes) -> Bytes {
  let msg = @gen.HealthCheckRequest::new()
  msg.set_service(@utf8.decode_lossy(service[:]))
  @mpproto.encode(msg) catch {
    _ => b""
  }
}

///|
/// Decode the `service` field of a `HealthCheckRequest`, or empty bytes when
/// absent or malformed.
pub fn decode_health_request(msg : Bytes) -> Bytes {
  let req = @gen.HealthCheckRequest::new()
  @mpproto.decode(msg[:], req) catch {
    _ => return b""
  }
  @utf8.encode(req.service())
}

///|
/// Encode a `HealthCheckResponse`.
pub fn encode_health_response(status : ServingStatus) -> Bytes {
  let resp = @gen.HealthCheckResponse::new()
  resp.set_status(status.code())
  @mpproto.encode(resp) catch {
    _ => b""
  }
}

///|
/// Decode the `status` field of a `HealthCheckResponse`; absent or malformed
/// reads as `StatusUnknown`.
pub fn decode_health_response(msg : Bytes) -> ServingStatus {
  let resp = @gen.HealthCheckResponse::new()
  @mpproto.decode(msg[:], resp) catch {
    _ => return StatusUnknown
  }
  ServingStatus::of(resp.status())
}

///|
/// The gRPC HTTP/2 path of the `Check` method.
pub let health_check_path : String = "/grpc.health.v1.Health/Check"

///|
/// The gRPC HTTP/2 path of the `Watch` method.
pub let health_watch_path : String = "/grpc.health.v1.Health/Watch"

///|
/// A `grpc.health.v1.Health` service backed by a per-service status table.
pub struct HealthService {
  statuses : Map[String, ServingStatus]
}

///|
/// A health service reporting the overall server as `SERVING`.
pub fn HealthService::new() -> HealthService {
  { statuses: Map([("", Serving)]), }
}

///|
/// Set the serving status of a named service (or the overall server with `""`).
pub fn HealthService::set_status(
  self : HealthService,
  service : String,
  status : ServingStatus,
) -> Unit {
  self.statuses[service] = status
}

///|
/// The serving status of a named service, or `ServiceUnknown`.
pub fn HealthService::check(
  self : HealthService,
  service : String,
) -> ServingStatus {
  match self.statuses.get(service) {
    Some(s) => s
    None => ServiceUnknown
  }
}

///|
/// The `(path, handler)` pairs implementing `Check` and `Watch`.
pub fn HealthService::handlers(
  self : HealthService,
) -> Array[(String, @stream.Handler)] {
  let check : @stream.Handler = Unary((ctx, req) => {
    let service = @utf8.decode_lossy(decode_health_request(req)[:])
    match self.check(service) {
      ServiceUnknown => {
        ctx.fail(@wire.Status::code(NotFound), "unknown service " + service)
        b""
      }
      status => encode_health_response(status)
    }
  })
  let watch : @stream.Handler = ServerStreaming((_ctx, req) => {
    let service = @utf8.decode_lossy(decode_health_request(req)[:])
    [encode_health_response(self.check(service))]
  })
  [(health_check_path, check), (health_watch_path, watch)]
}

///|
/// Register `Check` and `Watch` on a pure server engine.
pub fn HealthService::install(
  self : HealthService,
  server : @server.H2Server,
) -> Unit {
  for entry in self.handlers() {
    server.register_handler(entry.0, entry.1)
  }
}

///|
pub extend ServingStatus with Eq::{not_equal, equal}
