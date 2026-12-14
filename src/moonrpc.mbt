// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

// The façade: every subpackage's public surface re-exported as it was, so
// `@moonrpc.X` is still the X it was before the split. A program that wants only
// one layer imports that subpackage and links nothing else. Enum constructors
// do not travel through `pub using`, so a match on one names its subpackage:
// `@wire.Status::Ok`, not `@moonrpc.Status::Ok`.

///|
/// The metadata a call carries, the type moonhttp's HTTP/2 headers are.
pub using @header {type Header}

///|
pub using @wire {
  type Encoding,
  type Keepalive,
  type StatsHandler,
  type RpcStats,
  type ConnStats,
  type StatusError,
  type Method,
  type Status,
  accept_encodings,
  decode_message,
  default_max_frame_size,
  default_window_size,
  encode_message,
  is_binary_metadata,
  max_header_list_size,
  max_message_size,
  message_len,
  negotiated,
  metadata_value_from_wire,
  metadata_value_to_wire,
  split_messages,
}

///|
pub using @proto {
  trait Enum,
  trait Message,
  type EnumDescriptor,
  type EnumValueDescriptor,
  type FieldDescriptor,
  type FieldLabel,
  type FieldType,
  type FileDescriptor,
  type MessageDescriptor,
  type MethodDescriptor,
  type PbError,
  type PbReader,
  type PbWriter,
  type Schema,
  type ServiceDescriptor,
  type StatusDetails,
  type WireType,
  decode_file_descriptor_set,
  decode_status_details,
  detail_body,
  detail_type_url,
  encode_file_descriptor_set,
}

///|
pub using @stream {
  trait Registrar,
  type BidiHandler,
  type Responder,
  type Handler,
  type RpcContext,
  type Stream,
  type StreamError,
  type StreamEvent,
  type StreamState,
  parse_grpc_timeout,
  stream_id_valid_for_initiator,
  stream_is_client_initiated,
  stream_is_server_initiated,
}

///|
pub using @balance {
  type Backoff,
  type ConnectionPool,
  type ConnectivityState,
  type DnsRecord,
  type DnsResponse,
  type Attempts,
  type Hedging,
  type LbPolicy,
  type LoadBalancer,
  type Pushback,
  type Reconnect,
  type Retry,
  type MethodConfig,
  type ServiceConfig,
  type SubConn,
  type Throttle,
  type Throttling,
  dns_decode_response,
  dns_encode_query,
  dns_type_a,
  backoff,
  dns_type_aaaa,
  hedging,
  limit,
  retry,
}

///|
pub using @client {
  trait Caller,
  type CallReply,
  type ClientCall,
  type H2Client,
  type Invocation,
  encode_grpc_timeout,
  percent_decode,
}

///|
pub using @server {
  type Call,
  type CallInfo,
  type H2Server,
  type SrvStream,
  type StreamInterceptor,
  type UnaryInterceptor,
  default_max_streams,
}

///|
pub using @service {
  trait Codec,
  type CodecRegistry,
  type Counters,
  type ChannelNode,
  type JsonCodec,
  type ProtoCodec,
  type ServerNode,
  type Registry,
  type HealthService,
  type ReflectionRequest,
  type ReflectionResponse,
  type ReflectionService,
  type ServingStatus,
  json_codec,
  proto_codec,
  decode_health_request,
  decode_health_response,
  decode_reflection_request,
  decode_reflection_response,
  encode_health_request,
  encode_health_response,
  encode_reflection_request,
  health_check_path,
  health_watch_path,
  reflection_v1_path,
  reflection_v1alpha_path,
  unary,
  server_streaming,
  client_streaming,
  bidi,
  bidi_each,
}

///|
pub using @channelz {
  type ChannelzService,
  top_channels_path,
  servers_path,
  server_path,
  server_sockets_path,
  channel_path,
  subchannel_path,
  socket_path,
}
