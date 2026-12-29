// Google AIP-193 standard error detail types (google.rpc.*).

///|
/// `google.rpc.ErrorInfo`
#derive(Eq, Debug)
pub(all) struct ErrorInfo {
  reason : String
  domain : String
  metadata : Map[String, String]
}

///|
/// `google.rpc.RetryInfo`
#derive(Eq, Debug)
pub(all) struct RetryInfo {
  seconds : Int64
  nanos : Int32
}

///|
/// `google.rpc.DebugInfo`
#derive(Eq, Debug)
pub(all) struct DebugInfo {
  stack_entries : Array[String]
  detail : String
}

///|
/// One entry of `google.rpc.QuotaFailure`.
#derive(Eq, Debug)
pub(all) struct QuotaViolation {
  subject : String
  description : String
}

///|
/// `google.rpc.QuotaFailure`
#derive(Eq, Debug)
pub(all) struct QuotaFailure {
  violations : Array[QuotaViolation]
}

///|
/// One entry of `google.rpc.PreconditionFailure`.
#derive(Eq, Debug)
pub(all) struct PreconditionViolation {
  kind : String
  subject : String
  description : String
}

///|
/// `google.rpc.PreconditionFailure`
#derive(Eq, Debug)
pub(all) struct PreconditionFailure {
  violations : Array[PreconditionViolation]
}

///|
/// One field violation inside `google.rpc.BadRequest`.
#derive(Eq, Debug)
pub(all) struct FieldViolation {
  field : String
  description : String
}

///|
/// `google.rpc.BadRequest`
#derive(Eq, Debug)
pub(all) struct BadRequest {
  field_violations : Array[FieldViolation]
}

///|
/// `google.rpc.RequestInfo`
#derive(Eq, Debug)
pub(all) struct RequestInfo {
  request_id : String
  serving_data : String
}

///|
/// `google.rpc.ResourceInfo`
#derive(Eq, Debug)
pub(all) struct ResourceInfo {
  resource_type : String
  resource_name : String
  owner : String
  description : String
}

///|
/// One link inside `google.rpc.Help`.
#derive(Eq, Debug)
pub(all) struct HelpLink {
  description : String
  url : String
}

///|
/// `google.rpc.Help`
#derive(Eq, Debug)
pub(all) struct Help {
  links : Array[HelpLink]
}

///|
/// `google.rpc.LocalizedMessage`
#derive(Eq, Debug)
pub(all) struct LocalizedMessage {
  locale : String
  message : String
}

///|
/// Tagged union of all ten standard AIP-193 `google.rpc.*` error details.
#derive(Eq, Debug)
pub(all) enum RichDetail {
  ErrorInfo(ErrorInfo)
  RetryInfo(RetryInfo)
  DebugInfo(DebugInfo)
  QuotaFailure(QuotaFailure)
  PreconditionFailure(PreconditionFailure)
  BadRequest(BadRequest)
  RequestInfo(RequestInfo)
  ResourceInfo(ResourceInfo)
  Help(Help)
  LocalizedMessage(LocalizedMessage)
  Raw(type_url~ : String, value~ : Bytes)
}

///|
/// Canonical `type.googleapis.com/google.rpc.*` URL for a `RichDetail`.
pub fn RichDetail::type_url(self : RichDetail) -> String {
  match self {
    ErrorInfo(_) => "type.googleapis.com/google.rpc.ErrorInfo"
    RetryInfo(_) => "type.googleapis.com/google.rpc.RetryInfo"
    DebugInfo(_) => "type.googleapis.com/google.rpc.DebugInfo"
    QuotaFailure(_) => "type.googleapis.com/google.rpc.QuotaFailure"
    PreconditionFailure(_) =>
      "type.googleapis.com/google.rpc.PreconditionFailure"
    BadRequest(_) => "type.googleapis.com/google.rpc.BadRequest"
    RequestInfo(_) => "type.googleapis.com/google.rpc.RequestInfo"
    ResourceInfo(_) => "type.googleapis.com/google.rpc.ResourceInfo"
    Help(_) => "type.googleapis.com/google.rpc.Help"
    LocalizedMessage(_) => "type.googleapis.com/google.rpc.LocalizedMessage"
    Raw(type_url~, ..) => type_url
  }
}

///|
/// Short `google.rpc.*` type name used in Connect JSON error details.
pub fn RichDetail::type_name(self : RichDetail) -> String {
  let url = self.type_url()
  let prefix = "type.googleapis.com/"
  if url.has_prefix(prefix) {
    url[prefix.length():].to_owned()
  } else {
    url
  }
}
