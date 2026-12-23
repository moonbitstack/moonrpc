// The client half of rich errors: the trailer a non-OK call carries, read back into the
// status the server packed.

///|
test "client details: a grpc-status-details-bin trailer decodes to its status" {
  let any = @protobuf.Any::new()
  any.set_type_url("type.googleapis.com/greet.Badge")
  any.set_value(b"\x0a\x06denied")
  let packed = @gen.Status::new()
  packed.set_code(7)
  packed.set_message_field("no token")
  packed.details.push(any)
  let reply : CallReply = {
    status: b"200",
    grpc_status: 7,
    grpc_message: "no token",
    headers: [],
    messages: [],
    // The value as `CallReply` holds it: the reader has already undone the `-bin` base64.
    trailers: [
      { name: b"grpc-status-details-bin", value: @mpproto.encode(packed), },
    ],
    committed: true,
    unprocessed: false,
  }
  let details = reply.details().unwrap()
  assert_eq(details.code, 7)
  assert_eq(details.message, "no token")
  assert_eq(details.details.length(), 1)
  assert_eq(
    detail_type_url(details.details[0][:]).unwrap(),
    "type.googleapis.com/greet.Badge",
  )
  assert_eq(detail_body(details.details[0][:]).unwrap(), b"\x0a\x06denied")
}

///|
test "client details: a call with no details trailer has none to read" {
  let reply : CallReply = {
    status: b"200",
    grpc_status: 5,
    grpc_message: "gone",
    headers: [],
    messages: [],
    trailers: [{ name: b"grpc-status", value: b"5", }],
    committed: true,
    unprocessed: false,
  }
  assert_eq(reply.details(), None)
}

///|
test "client details: a trailer that does not decode is no detail, not a panic" {
  let reply : CallReply = {
    status: b"200",
    grpc_status: 13,
    grpc_message: "",
    headers: [],
    messages: [],
    trailers: [
      { name: b"grpc-status-details-bin", value: b"bm90IGEgc3RhdHVz", },
    ],
    committed: true,
    unprocessed: false,
  }
  assert_eq(reply.details(), None)
}
