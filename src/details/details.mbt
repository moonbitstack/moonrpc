// Serialization helpers for Google AIP-193 rich errors:
//   - Protobuf `google.protobuf.Any` wire encoding for `grpc-status-details-bin`
//   - Connect JSON `error.details` object encoding & decoding
//   - `fail_with_details` convenience helper for `RpcContext`

///|
fn write_varint(buf : Buffer, v : Int64) -> Unit {
  let mut x = v.reinterpret_as_uint64()
  while x >= 0x80UL {
    buf.write_byte(((x & 0x7fUL) | 0x80UL).to_byte())
    x = x >> 7
  }
  buf.write_byte(x.to_byte())
}

///|
fn write_tag(buf : Buffer, field : Int32, wire_type : Int32) -> Unit {
  write_varint(buf, ((field << 3) | wire_type).to_int64())
}

///|
fn write_bytes_field(buf : Buffer, field : Int32, data : Bytes) -> Unit {
  if data.length() == 0 {
    return
  }
  write_tag(buf, field, 2)
  write_varint(buf, data.length().to_int64())
  buf.write_bytesview(data)
}

///|
fn write_string_field(buf : Buffer, field : Int32, s : String) -> Unit {
  if s.length() == 0 {
    return
  }
  write_bytes_field(buf, field, @utf8.encode(s))
}

///|
fn pack_any(type_url : String, value : Bytes) -> Bytes {
  let buf = Buffer()
  write_string_field(buf, 1, type_url)
  write_bytes_field(buf, 2, value)
  buf.to_bytes()
}

///|
/// Encode a `RichDetail` as a Connect-compatible `Json` value.
pub fn RichDetail::to_json(self : RichDetail) -> Json {
  match self {
    ErrorInfo(info) => {
      let meta : Map[String, Json] = Map([])
      for k, v in info.metadata {
        meta[k] = Json::string(v)
      }
      Json::object({
        "reason": Json::string(info.reason),
        "domain": Json::string(info.domain),
        "metadata": Json::object(meta),
      })
    }
    RetryInfo(info) =>
      Json::object({
        "seconds": Json::string(info.seconds.to_string()),
        "nanos": Json::number(info.nanos.to_double()),
      })
    DebugInfo(info) =>
      Json::object({
        "stackEntries": Json::array(
          info.stack_entries.map(s => Json::string(s)),
        ),
        "detail": Json::string(info.detail),
      })
    QuotaFailure(q) =>
      Json::object({
        "violations": Json::array(
          q.violations.map(v => {
            Json::object({
              "subject": Json::string(v.subject),
              "description": Json::string(v.description),
            })
          }),
        ),
      })
    PreconditionFailure(p) =>
      Json::object({
        "violations": Json::array(
          p.violations.map(v => {
            Json::object({
              "type": Json::string(v.kind),
              "subject": Json::string(v.subject),
              "description": Json::string(v.description),
            })
          }),
        ),
      })
    BadRequest(b) =>
      Json::object({
        "fieldViolations": Json::array(
          b.field_violations.map(v => {
            Json::object({
              "field": Json::string(v.field),
              "description": Json::string(v.description),
            })
          }),
        ),
      })
    RequestInfo(r) =>
      Json::object({
        "requestId": Json::string(r.request_id),
        "servingData": Json::string(r.serving_data),
      })
    ResourceInfo(r) =>
      Json::object({
        "resourceType": Json::string(r.resource_type),
        "resourceName": Json::string(r.resource_name),
        "owner": Json::string(r.owner),
        "description": Json::string(r.description),
      })
    Help(h) =>
      Json::object({
        "links": Json::array(
          h.links.map(l => {
            Json::object({
              "description": Json::string(l.description),
              "url": Json::string(l.url),
            })
          }),
        ),
      })
    LocalizedMessage(m) =>
      Json::object({
        "locale": Json::string(m.locale),
        "message": Json::string(m.message),
      })
    Raw(value~, ..) =>
      Json::object({ "value": Json::string(@base64.encode(value[:])) })
  }
}

///|
/// Encode a `RichDetail` as a `google.protobuf.Any` binary message.
pub fn RichDetail::to_any_bytes(self : RichDetail) -> Bytes {
  match self {
    Raw(type_url~, value~) => pack_any(type_url, value)
    other =>
      pack_any(other.type_url(), @utf8.encode(@moonjson.dumps(other.to_json())))
  }
}

///|
/// Wrap a `RichDetail` into the Connect JSON `{"type", "value", "debug"}` shape.
pub fn RichDetail::to_connect_detail(self : RichDetail) -> Json {
  let encoded = self.to_any_bytes()
  Json::object({
    "type": Json::string(self.type_name()),
    "value": Json::string(@base64.encode(encoded[:])),
    "debug": self.to_json(),
  })
}

///|
/// Decode a `RichDetail` from its type URL and JSON payload.
pub fn RichDetail::from_json(type_name : String, value : Json) -> RichDetail? {
  let short = if type_name.has_prefix("type.googleapis.com/") {
    type_name["type.googleapis.com/".length():].to_owned()
  } else {
    type_name
  }
  match (short, value) {
    ("google.rpc.ErrorInfo", Object(m)) => {
      let reason = json_str(m, "reason")
      let domain = json_str(m, "domain")
      let meta : Map[String, String] = Map([])
      match m.get("metadata") {
        Some(Object(mm)) =>
          for k, v in mm {
            match v {
              String(s) => meta[k] = s
              _ => ()
            }
          }
        _ => ()
      }
      Some(ErrorInfo({ reason, domain, metadata: meta, }))
    }
    ("google.rpc.RetryInfo", Object(m)) => {
      let seconds = @string.parse_int64(json_str(m, "seconds")) catch {
        _ => 0L
      }
      let nanos = match m.get("nanos") {
        Some(Number(n, ..)) => n.to_int()
        _ => 0
      }
      Some(RetryInfo({ seconds, nanos, }))
    }
    ("google.rpc.BadRequest", Object(m)) => {
      let violations : Array[FieldViolation] = []
      match m.get("fieldViolations") {
        Some(Array(items)) =>
          for item in items {
            match item {
              Object(fm) =>
                violations.push({
                  field: json_str(fm, "field"),
                  description: json_str(fm, "description"),
                })
              _ => ()
            }
          }
        _ => ()
      }
      Some(BadRequest({ field_violations: violations, }))
    }
    ("google.rpc.RequestInfo", Object(m)) =>
      Some(
        RequestInfo({
          request_id: json_str(m, "requestId"),
          serving_data: json_str(m, "servingData"),
        }),
      )
    ("google.rpc.ResourceInfo", Object(m)) =>
      Some(
        ResourceInfo({
          resource_type: json_str(m, "resourceType"),
          resource_name: json_str(m, "resourceName"),
          owner: json_str(m, "owner"),
          description: json_str(m, "description"),
        }),
      )
    ("google.rpc.LocalizedMessage", Object(m)) =>
      Some(
        LocalizedMessage({
          locale: json_str(m, "locale"),
          message: json_str(m, "message"),
        }),
      )
    _ => None
  }
}

///|
fn json_str(m : Map[String, Json], key : String) -> String {
  match m.get(key) {
    Some(String(s)) => s
    _ => ""
  }
}

///|
/// Fail an `RpcContext` with a gRPC status and attach AIP-193 rich error
/// details in a single call.
pub fn fail_with_details(
  ctx : @stream.RpcContext,
  status : @wire.Status,
  message : String,
  details : Array[RichDetail],
) -> Unit {
  ctx.fail(status.code(), message)
  for d in details {
    ctx.add_error_detail(d.to_any_bytes())
  }
}
