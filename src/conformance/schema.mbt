///|
let service_proto_tail : String =
  #|  UnaryResponseDefinition response_definition = 1;
  #|
  #|  // Additional data. Only used to pad the request size to test large request messages.
  #|  bytes request_data = 2;
  #|}
  #|
  #|message IdempotentUnaryResponse {
  #|  // The conformance payload to respond with.
  #|  ConformancePayload payload = 1;
  #|}
  #|
  #|message ServerStreamRequest {
  #|  // The response definition which should be returned in the conformance payload.
  #|  StreamResponseDefinition response_definition = 1;
  #|
  #|  // Additional data. Only used to pad the request size to test large request messages.
  #|  bytes request_data = 2;
  #|}
  #|
  #|message ServerStreamResponse {
  #|  // The conformance payload to respond with
  #|  ConformancePayload payload = 1;
  #|}
  #|
  #|message ClientStreamRequest {
  #|  // Tells the server how to reply once all client messages are
  #|  // complete. Required in the first message in the stream, but
  #|  // should be ignored in subsequent messages.
  #|  UnaryResponseDefinition response_definition = 1;
  #|
  #|  // Additional data for subsequent messages in the stream. Also
  #|  // used to pad the request size to test large request messages.
  #|  bytes request_data = 2;
  #|}
  #|
  #|message ClientStreamResponse {
  #|  // The conformance payload to respond with
  #|  ConformancePayload payload = 1;
  #|}
  #|
  #|message BidiStreamRequest {
  #|  // Tells the server how to reply; required in the first message
  #|  // in the stream. Should be ignored in subsequent messages.
  #|  StreamResponseDefinition response_definition = 1;
  #|
  #|  // Tells the server whether it should wait for each request
  #|  // before sending a response.
  #|  //
  #|  // If true, it indicates the server should effectively interleave the
  #|  // stream so messages are sent in request->response pairs.
  #|  //
  #|  // If false, then the response stream will be sent once all request messages
  #|  // are finished sending with the only delays between messages
  #|  // being the optional fixed milliseconds defined in the response
  #|  // definition.
  #|  //
  #|  // This field is only relevant in the first message in the stream
  #|  // and should be ignored in subsequent messages.
  #|  bool full_duplex = 2;
  #|
  #|  // Additional data for subsequent messages in the stream. Also
  #|  // used to pad the request size to test large request messages.
  #|  bytes request_data = 3;
  #|}
  #|
  #|message BidiStreamResponse {
  #|  // The conformance payload to respond with
  #|  ConformancePayload payload = 1;
  #|}
  #|
  #|message UnimplementedRequest {}
  #|
  #|message UnimplementedResponse {}
  #|
  #|message ConformancePayload {
  #|  // Any response data specified in the response definition to the server should be
  #|  // echoed back here.
  #|  bytes data = 1;
  #|
  #|  // Echoes back information about the request stream observed so far.
  #|  RequestInfo request_info = 2;
  #|  message RequestInfo {
  #|    // The server echos back the request headers it observed here.
  #|    repeated Header request_headers = 1;
  #|    // The timeout observed that was included in the request. Other timeouts use a
  #|    // type of uint32, but we want to be lenient here to allow whatever value the RPC
  #|    // server observes, even if it's outside the range of uint32.
  #|    optional int64 timeout_ms = 2;
  #|    // The server should echo back all requests received.
  #|    // For unary and server-streaming requests, this should always contain a single request
  #|    // For client-streaming and half-duplex bidi-streaming, this should contain
  #|    // all client requests in the order received and be present in each response.
  #|    // For full-duplex bidirectional-streaming, this should contain all requests in the order
  #|    // they were received since the last sent response.
  #|    repeated google.protobuf.Any requests = 3;
  #|    // If present, the request used the Connect protocol and a GET method. This
  #|    // captures other relevant information about the request. If a server implementation
  #|    // is unable to populate this (due to the server framework not exposing all of these
  #|    // details to application code), it may be an empty message. This implies that the
  #|    // server framework, at a minimum, at least expose to application code whether the
  #|    // request used GET vs. POST.
  #|    ConnectGetInfo connect_get_info = 4;
  #|  }
  #|  message ConnectGetInfo {
  #|    // The query params observed in the request URL.
  #|    repeated Header query_params = 1;
  #|  }
  #|}
  #|
  #|// An error definition used for specifying a desired error response
  #|message Error {
  #|  // The error code.
  #|  // For a list of Connect error codes see: https://connectrpc.com/docs/protocol#error-codes
  #|  Code code = 1;
  #|  // If this value is absent in a test case response definition, the contents of the
  #|  // actual error message will not be checked. This is useful for certain kinds of
  #|  // error conditions where the exact message to be used is not specified, only the
  #|  // code.
  #|  optional string message = 2;
  #|  // Errors in Connect and gRPC protocols can have arbitrary messages
  #|  // attached to them, which are known as error details.
  #|  repeated google.protobuf.Any details = 3;
  #|}
  #|
  #|// A tuple of name and values (ASCII) for a header or trailer entry.
  #|message Header {
  #|  // Header/trailer name (key).
  #|  string name = 1;
  #|  // Header/trailer value. This is repeated to explicitly support headers and
  #|  // trailers where a key is repeated. In such a case, these values must be in
  #|  // the same order as which values appeared in the header or trailer block.
  #|  repeated string value = 2;
  #|}
  #|
  #|// RawHTTPRequest models a raw HTTP request. This can be used to craft
  #|// custom requests with odd properties (including certain kinds of
  #|// malformed requests) to test edge cases in servers.
  #|message RawHTTPRequest {
  #|  // The HTTP verb (i.e. GET , POST).
  #|  string verb = 1;
  #|  // The URI to send the request to.
  #|  string uri = 2;
  #|  // Any headers to set on the request.
  #|  repeated Header headers = 3;
  #|
  #|  // These query params will be encoded and added to the uri before
  #|  // the request is sent.
  #|  repeated Header raw_query_params = 4;
  #|  // This provides an easier way to define a complex binary query param
  #|  // than having to write literal base64-encoded bytes in raw_query_params.
  #|  repeated EncodedQueryParam encoded_query_params = 5;
  #|  message EncodedQueryParam {
  #|    // Query param name.
  #|    string name = 1;
  #|    // Query param value.
  #|    MessageContents value = 2;
  #|    // If true, the message contents will be base64-encoded and the
  #|    // resulting string used as the query parameter value.
  #|    bool base64_encode = 3;
  #|  }
  #|
  #|  oneof body {
  #|    // The body is a single message.
  #|    MessageContents unary = 6;
  #|    // The body is a stream, encoded using a five-byte
  #|    // prefix before each item in the stream.
  #|    StreamContents stream = 7;
  #|  }
  #|}
  #|
  #|// MessageContents represents a message in a request body.
  #|message MessageContents {
  #|  // The message data can be defined in one of three ways.
  #|  oneof data {
  #|    // Arbitrary bytes.
  #|    bytes binary = 1;
  #|    // Arbitrary text.
  #|    string text = 2;
  #|    // An actual message. The message inside the Any will be
  #|    // serialized to the protobuf binary formats, and the
  #|    // resulting bytes will be the contents.
  #|    google.protobuf.Any binary_message = 3;
  #|  }
  #|  // If specified and not identity, the above data will be
  #|  // compressed using the given algorithm.
  #|  Compression compression = 4;
  #|}
  #|
  #|// StreamContents represents a sequence of messages in a request body.
  #|message StreamContents {
  #|  // The messages in the stream.
  #|  repeated StreamItem items = 1;
  #|  message StreamItem {
  #|    uint32 flags = 1; // must be in the range 0 to 255.
  #|    optional uint32 length = 2; // if absent use actual length of payload
  #|    MessageContents payload = 3;
  #|  }
  #|}
  #|
  #|// RawHTTPResponse models a raw HTTP response. This can be used to craft
  #|// custom responses with odd properties (including certain kinds of
  #|// malformed responses) to test edge cases in clients.
  #|message RawHTTPResponse {
  #|  // If status code is not specified, it will default to a 200 response code.
  #|  uint32 status_code = 1;
  #|  // Headers to be set on the response.
  #|  repeated Header headers = 2;
  #|  oneof body {
  #|    // The body is a single message.
  #|    MessageContents unary = 3;
  #|    // The body is a stream, encoded using a five-byte
  #|    // prefix before each item in the stream.
  #|    StreamContents stream = 4;
  #|  }
  #|  // Trailers to be set on the response.
  #|  repeated Header trailers = 5;
  #|}
