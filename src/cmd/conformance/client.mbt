// The client half of the Connect conformance suite: the runner writes one length-delimited
// `ClientCompatRequest` to standard input for every case, and this process writes one
// length-delimited `ClientCompatResponse` back for each.
//
// The runner compares the result against what the test case says should happen, so the work
// here is to run the call the request describes and report it in the runner's own terms: the
// headers and trailers as lists of values, the payloads exactly as the server wrote them, and
// the failure as the protocol's status code rather than as an error of this program. A message
// the server sent is relayed, not re-encoded: the payload is the bytes between the response
// message's field tag and the next field, so a `ConformancePayload` this build has no schema
// for still reaches the runner intact.

///|
/// The request as this driver needs it, decoded from the runner's `ClientCompatRequest`.
priv struct Case {
  mut name : String
  mut http_version : Int32
  mut codec : Int32
  mut compression : Int32
  mut host : String
  mut port : Int32
  mut tls_cert : Bytes
  mut receive_limit : Int32
  mut service : String
  mut method_name : String
  mut stream_type : Int32
  mut use_get : Bool
  headers : Array[(String, Array[String])]
  // Every request message's type URL and its protobuf bytes, which is what an `Any` carries.
  mut type_url : String
  messages : Array[Bytes]
  mut timeout_ms : Int32?
  mut request_delay_ms : Int32
  // Which way the caller gives up, and after how long.
  mut cancel_kind : Int32
  mut cancel_present : Bool
  mut cancel_millis : Int32
  mut cancel_responses : Int32
}

///|
let stream_unary : Int32 = 1

///|
let stream_client : Int32 = 2

///|
let stream_server : Int32 = 3

///|
let stream_half_bidi : Int32 = 4

///|
let stream_full_bidi : Int32 = 5

///|

///|
let codec_json : Int32 = 2

///|
/// The TLS client a case needs, or `None` for plaintext. The runner sends the reference
/// server's PEM certificate in the request; it becomes the trust root, and ALPN names the one
/// HTTP version this call is about to speak.
fn tls_client(case : Case) -> @tls.Client? {
  if case.tls_cert.length() == 0 {
    return None
  }
  let roots = @x509.Roots::pem(@utf8.decode_lossy(case.tls_cert)) catch {
    _ => return None
  }
  let protocols = if case.http_version == 2 { ["h2"] } else { ["http/1.1"] }
  Some(@net.client_tls(roots, protocols~))
}

///|
/// The wire name of a `Compression` enum value from the conformance definitions.
fn compression_name(code : Int32) -> String {
  match code {
    2 => "gzip"
    3 => "br"
    4 => "zstd"
    5 => "deflate"
    6 => "snappy"
    _ => "identity"
  }
}

///|
/// The driver's entry point: one request in, one result out, until the runner closes stdin.
pub fn client_main() -> Unit {
  @async.run_async_main(() => {
    for ;; {
      let frame = read_delimited() catch { _ => break }
      let request = match frame {
        None => break
        Some(bytes) => bytes
      }
      let answer = run_case(request)
      write_delimited(answer) catch {
        _ => break
      }
    }
  })
}

///|
/// A message behind a four-octet big-endian length, which is the framing the suite's handshake
/// uses in both directions.
async fn read_delimited() -> Bytes? {
  let head = @stdio.stdin.read_exactly(4)
  let mut length = 0
  for i in 0..<4 {
    length = (length << 8) | head[i].to_int()
  }
  if length <= 0 || length > 16 * 1024 * 1024 {
    return None
  }
  Some(@stdio.stdin.read_exactly(length))
}

///|
async fn write_delimited(message : Bytes) -> Unit {
  let out = @buffer.Buffer()
  let length = message.length()
  out.write_byte(((length >> 24) & 0xFF).to_byte())
  out.write_byte(((length >> 16) & 0xFF).to_byte())
  out.write_byte(((length >> 8) & 0xFF).to_byte())
  out.write_byte((length & 0xFF).to_byte())
  out.write_bytesview(message)
  @stdio.stdout.write(out.to_bytes())
}

// -- the request ------------------------------------------------------------

///|
/// Decode one `ClientCompatRequest`.
fn Case::decode(bytes : Bytes) -> Case raise @mpwire.Refused {
  let reader = @pb.Reader::new(bytes)
  let c : Case = {
    name: "",
    http_version: 0,
    codec: 0,
    compression: 0,
    host: "127.0.0.1",
    port: 0,
    tls_cert: b"",
    receive_limit: 0,
    service: "connectrpc.conformance.v1.ConformanceService",
    method_name: "",
    stream_type: 0,
    use_get: false,
    headers: [],
    type_url: "",
    messages: [],
    timeout_ms: None,
    request_delay_ms: 0,
    cancel_kind: 0,
    cancel_present: false,
    cancel_millis: 0,
    cancel_responses: 0,
  }
  while !reader.eof() {
    let (field, wire) = reader.read_tag()
    match field {
      1 => c.name = reader.read_string()
      2 => c.http_version = reader.read_varint().to_int()
      4 => c.codec = reader.read_varint().to_int()
      5 => c.compression = reader.read_varint().to_int()
      6 => c.host = reader.read_string()
      7 => c.port = reader.read_varint().to_int()
      8 => c.tls_cert = reader.read_len_delim()
      10 => c.receive_limit = reader.read_varint().to_int()
      11 => c.service = reader.read_string()
      12 => c.method_name = reader.read_string()
      13 => c.stream_type = reader.read_varint().to_int()
      14 => c.use_get = reader.read_varint().to_int() != 0
      15 => c.headers.push(read_header(reader.read_len_delim()))
      16 => {
        let any = read_any(reader.read_len_delim())
        c.type_url = any.0
        c.messages.push(any.1)
      }
      17 => c.timeout_ms = Some(reader.read_varint().to_int())
      18 => c.request_delay_ms = reader.read_varint().to_int()
      19 => {
        let (kind, millis, responses) = read_cancel(reader.read_len_delim())
        c.cancel_present = true
        c.cancel_kind = kind
        c.cancel_millis = millis
        c.cancel_responses = responses
      }
      _ => reader.skip(wire)
    }
  }
  c
}

///|
/// A `Header`: a name and the values it carried, in order.
fn read_header(bytes : Bytes) -> (String, Array[String]) raise @mpwire.Refused {
  let reader = @pb.Reader::new(bytes)
  let mut name = ""
  let values : Array[String] = []
  while !reader.eof() {
    let (field, wire) = reader.read_tag()
    match field {
      1 => name = reader.read_string()
      2 => values.push(reader.read_string())
      _ => reader.skip(wire)
    }
  }
  (name, values)
}

///|
/// A `google.protobuf.Any`: the type's URL and the message's own bytes.
fn read_any(bytes : Bytes) -> (String, Bytes) raise @mpwire.Refused {
  let reader = @pb.Reader::new(bytes)
  let mut url = ""
  let mut value = b""
  while !reader.eof() {
    let (field, wire) = reader.read_tag()
    match field {
      1 => url = reader.read_string()
      2 => value = reader.read_len_delim()
      _ => reader.skip(wire)
    }
  }
  (url, value)
}

///|
/// `ClientCompatRequest.Cancel`: which of the three ways, as a kind this driver switches on.
fn read_cancel(bytes : Bytes) -> (Int32, Int32, Int32) raise @mpwire.Refused {
  let reader = @pb.Reader::new(bytes)
  let mut kind = 0
  let mut millis = 0
  let mut responses = 0
  while !reader.eof() {
    let (field, wire) = reader.read_tag()
    match field {
      1 => {
        // `before_close_send`: cancel instead of closing the send side.
        ignore(reader.read_len_delim())
        kind = 1
      }
      2 => {
        millis = reader.read_varint().to_int()
        kind = 2
      }
      3 => {
        responses = reader.read_varint().to_int()
        kind = 3
      }
      _ => reader.skip(wire)
    }
  }
  (kind, millis, responses)
}

// -- running one case -------------------------------------------------------

///|
/// One case: the call, and the result in the runner's terms. Nothing here raises — a failure is
/// part of the answer, and a driver that died on one would stop answering the rest.
async fn run_case(request : Bytes) -> Bytes {
  let case = Case::decode(request) catch {
    e => return client_error("", "the request did not decode: " + e.to_string())
  }
  // One case may not hold up the rest: the runner gives each twenty seconds, and a driver
  // that hung on one would stop answering every case behind it.
  let outcome : Result[Result_?, Error] = Ok(
    @async.with_timeout_opt(15000, () => perform(case)),
  ) catch {
    e => Err(e)
  }
  match outcome {
    Ok(Some(result)) => ok_response(case.name, result)
    Ok(None) =>
      client_error(case.name, "the case did not finish in fifteen seconds")
    Err(e) => client_error(case.name, e.to_string())
  }
}

///|
/// What a call produced, in the terms the response message is written in.
priv struct Result_ {
  headers : Array[(String, Array[String])]
  trailers : Array[(String, Array[String])]
  payloads : Array[Bytes]
  error : Bytes?
}
