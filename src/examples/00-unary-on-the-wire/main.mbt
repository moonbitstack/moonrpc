// The exact bytes a gRPC client puts on the wire for one unary call —
// greet.Greeter/SayHello — assembled from moonrpc's pure codecs with no server
// and no socket: the HTTP/2 frame layer (RFC 7540), an HPACK header block
// (RFC 7541), the length-prefixed gRPC message, and the protobuf body. The same
// bytes are then decoded straight back, the way a reader drains them off a
// connection.
//
//     moon run src/examples/00-unary-on-the-wire

///|
fn ascii(s : String) -> Bytes {
  let buf = Buffer()
  for i = 0; i < s.length(); i = i + 1 {
    buf.write_byte((s[i].to_int() & 0xFF).to_byte())
  }
  buf.to_bytes()
}

///|
/// A `HelloRequest { name = 1 }` in the proto3 binary format.
fn hello_request(name : String) -> Bytes {
  let buf = @buffer.Buffer()
  @pbwire.append_tag(buf, 1, LengthDelimited)
  @pbwire.append_string(buf, name[:])
  buf.to_bytes()
}

///|
/// The HEADERS a unary caller sends: the HTTP/2 pseudo-headers, the gRPC content
/// type, and `te: trailers`.
fn request_headers(rpc : @moonrpc.Method) -> Array[@header.Header] {
  [
    { name: b":method", value: b"POST", },
    { name: b":scheme", value: b"http", },
    { name: b":path", value: ascii(rpc.path()), },
    { name: b":authority", value: b"127.0.0.1:50051", },
    { name: b"content-type", value: b"application/grpc+proto", },
    { name: b"te", value: b"trailers", },
  ]
}

///|
#coverage.skip
fn main {
  let rpc = @moonrpc.Method::{ service: "greet.Greeter", name: "SayHello", }
  let headers = request_headers(rpc)
  let block = @hpack.Encoder::new().encode(headers)
  let msg = @moonrpc.encode_message(hello_request("heke1228"))
  let head = @http2.Frame::Headers(
    stream_id=1,
    fragment=block,
    end_stream=false,
    end_headers=true,
    priority=None,
    padding=0,
  )
  let data = @http2.Frame::Data(
    stream_id=1,
    data=msg,
    end_stream=true,
    padding=0,
  )
  let wire = {
    let buf = Buffer()
    buf.write_bytesview(head.encode())
    buf.write_bytesview(data.encode())
    buf.to_bytes()
  }
  println("POST \{rpc.path()}")
  println(
    "\{wire.length()} octets on the wire: HEADERS + DATA(END_STREAM) on stream 1",
  )
  let dec = @hpack.Decoder::new()
  let mut off = 0
  try {
    while off < wire.length() {
      let (frame, consumed) = @http2.decode(wire, offset=off)
      off += consumed
      match frame {
        Headers(fragment~, ..) => {
          let back = dec.decode(fragment)
          let same = if back == headers { "ok" } else { "MISMATCH" }
          println("  \{back.length()} headers, HPACK round-trip: \{same}")
        }
        Data(data~, ..) => {
          let (compressed, payload) = @moonrpc.decode_message(data).unwrap()
          let (field, _, next) = @pbwire.consume_tag(
            payload[:],
            at=0,
            limit=payload.length(),
          )
          let (name, _) = @pbwire.consume_string(
            payload[:],
            at=next,
            limit=payload.length(),
          )
          println(
            "  message: compressed=\{compressed}, field \{field} = \{name}",
          )
        }
        _ => ()
      }
    }
  } catch {
    _ => println("  wire did not decode")
  }
  let ok : @moonrpc.Status = Ok
  let missing : @moonrpc.Status = NotFound
  println(
    "grpc-status \{ok.code()} = \{ok.name()}, \{missing.code()} = \{missing.name()}",
  )
}
