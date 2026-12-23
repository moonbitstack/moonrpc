// Reading the rich half of an error: the `google.rpc.Status` a server packs into
// `grpc-status-details-bin`, which carries the `Any` details a plain `grpc-status` cannot.

///|
/// A `google.rpc.Status` as it arrives in the `grpc-status-details-bin` trailer:
/// the status code, the message, and the serialized `google.protobuf.Any` details
/// in order.
#derive(Eq, Debug)
pub(all) struct StatusDetails {
  code : Int32
  message : String
  details : Array[Bytes]
}

///|
pub extend StatusDetails with Eq::{not_equal, equal}

///|
pub extend StatusDetails with Debug::{to_repr}

///|
/// Decode a `google.rpc.Status` from wire bytes, or `None` when malformed.
pub fn decode_status_details(body : BytesView) -> StatusDetails? {
  let msg = @gen.Status::new()
  @mpproto.decode(body, msg) catch {
    _ => return None
  }
  let details : Array[Bytes] = []
  for item in msg.details {
    let encoded = @mpproto.encode(item) catch { _ => return None }
    details.push(encoded)
  }
  Some({ code: msg.code(), message: msg.message_field(), details, })
}

///|
/// The type URL of a `google.protobuf.Any` detail, or `None` when malformed.
pub fn detail_type_url(detail : BytesView) -> String? {
  let any = @protobuf.Any::new()
  @mpproto.decode(detail, any) catch {
    _ => return None
  }
  if any.type_url().length() > 0 {
    Some(any.type_url())
  } else {
    None
  }
}

///|
/// The body bytes of a `google.protobuf.Any` detail, or `None` when malformed.
pub fn detail_body(detail : BytesView) -> Bytes? {
  let any = @protobuf.Any::new()
  @mpproto.decode(detail, any) catch {
    _ => return None
  }
  Some(any.value())
}

///|
/// The `google.rpc.Status` this call ended with, when the server sent one in
/// `grpc-status-details-bin`; `None` when it sent none, or when the trailer does not decode.
pub fn CallReply::details(self : CallReply) -> StatusDetails? {
  for h in self.trailers {
    if h.name == b"grpc-status-details-bin" {
      // `trailers` already holds the decoded bytes (base64 already undone).
      return decode_status_details(h.value[:])
    }
  }
  None
}
