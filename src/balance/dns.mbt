// A DNS message codec (RFC 1035 §4) — the wire primitive gRPC's `dns:///` name
// resolver needs: encode a recursion-desired A/AAAA query, decode the response, and
// pull out the resolved addresses. Backed by `moonbitstack/moondns`.

///|
/// The DNS record type for an IPv4 address.
pub let dns_type_a : Int32 = 1

///|
/// The DNS record type for an IPv6 address.
pub let dns_type_aaaa : Int32 = 28

///|
/// One answer resource record, carrying the textual address for A/AAAA records (empty
/// for other types).
#derive(Eq, Debug)
pub(all) struct DnsRecord {
  name : String
  rtype : Int32
  ttl : Int32
  address : String
}

///|
/// A decoded DNS response: the transaction id echoed back, the response code (0 =
/// NOERROR), and the answer records.
#derive(Eq, Debug)
pub(all) struct DnsResponse {
  id : Int32
  rcode : Int32
  answers : Array[DnsRecord]
}

///|
/// Format a 16-octet AAAA record as eight colon-separated hextets (RFC 4291 §2.2 form
/// 1 — the full, uncompressed representation, which is unambiguous and connectable).
fn dns_format_aaaa(msg : Bytes) -> String {
  if msg.length() != 16 {
    return ""
  }
  let out = StringBuilder()
  for g = 0; g < 8; g = g + 1 {
    if g > 0 {
      out.write_char(':')
    }
    let val = (msg[g * 2].to_int() << 8) | msg[g * 2 + 1].to_int()
    out.write_string(val.to_string(radix=16))
  }
  out.to_string()
}

///|
/// Encode a standard recursion-desired query for `name` of type `qtype` (`dns_type_a`
/// or `dns_type_aaaa`) in class IN, with transaction id `id`.
pub fn dns_encode_query(id : Int32, name : String, qtype : Int32) -> Bytes {
  let qname = @moondns.Name::parse(name[:]) catch { _ => @moondns.Name::root() }
  @moondns.Message::query(id~, qname, @moondns.RecordType::from_u16(qtype)).encode(
    compress=false,
  ) catch {
    _ => b""
  }
}

///|
/// Decode a DNS response: echoed id, response code, and every answer record (A/AAAA
/// records carry their textual address). Questions are skipped; authority and
/// additional sections are ignored.
pub fn dns_decode_response(msg : Bytes) -> DnsResponse {
  let decoded = @moondns.Message::decode(msg[:]) catch {
    _ => return { id: 0, rcode: 1, answers: [], }
  }
  let answers : Array[DnsRecord] = []
  for rr in decoded.answers {
    let address = match rr.rdata {
      A(addr) => addr.to_string()
      AAAA(addr) => dns_format_aaaa(addr.encode())
      _ => ""
    }
    answers.push({
      name: rr.name.to_ascii(),
      rtype: rr.rtype.to_u16(),
      ttl: rr.ttl.reinterpret_as_int(),
      address,
    })
  }
  { id: decoded.header.id, rcode: decoded.header.rcode.to_int(), answers, }
}

///|
/// Every resolved A/AAAA address in the response, in record order.
pub fn DnsResponse::addresses(self : DnsResponse) -> Array[String] {
  let out : Array[String] = []
  for r in self.answers {
    if r.address != "" {
      out.push(r.address)
    }
  }
  out
}

///|
pub extend DnsRecord with Debug::{to_repr}

///|
pub extend DnsRecord with Eq::{not_equal, equal}

///|
pub extend DnsResponse with Debug::{to_repr}

///|
pub extend DnsResponse with Eq::{not_equal, equal}
