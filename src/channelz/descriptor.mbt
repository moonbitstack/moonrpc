// The descriptor of grpc/channelz/v1/channelz.proto, field for field with the
// canonical file, so reflection lists and describes the service exactly as a
// channelz client expects. The message codecs are in `messages.mbt`; this file is
// the schema alone.

///|
fn f(
  name : String,
  number : Int32,
  type_code : Int32,
  label~ : Int32 = 1,
  type_name~ : String = "",
  oneof? : Int32,
  optional~ : Bool = false,
) -> @mpdesc.FieldDescriptorProto {
  {
    name,
    number,
    label,
    type_code,
    type_name: if type_name.length() > 0 {
      Some(type_name)
    } else {
      None
    },
    json_name: None,
    default_value: None,
    oneof_index: oneof,
    proto3_optional: optional,
    packed_off: false,
    extendee: None,
    features: @mpdesc.features_auto,
    options: [],
  }
}

///|
fn m(
  name : String,
  fields : Array[@mpdesc.FieldDescriptorProto],
  nested~ : Array[@mpdesc.DescriptorProto] = [],
  enums~ : Array[@mpdesc.EnumDescriptorProto] = [],
  oneofs~ : Array[String] = [],
) -> @mpdesc.DescriptorProto {
  {
    name,
    field: fields,
    nested_type: nested,
    enum_type: enums,
    extension: [],
    oneof_decl: oneofs.map(n => @mpdesc.OneofDescriptorProto::{ name: n, }),
    reserved_range: [],
    reserved_name: [],
    extension_range: [],
    map_entry: false,
    features: @mpdesc.features_auto,
    options: [],
  }
}

///|
fn e(
  name : String,
  values : Array[@mpdesc.EnumValueDescriptorProto],
) -> @mpdesc.EnumDescriptorProto {
  { name, value: values, features: @mpdesc.features_auto, options: [], }
}

///|
fn v(name : String, number : Int32) -> @mpdesc.EnumValueDescriptorProto {
  { name, number, }
}

///|
fn channel_ref() -> @mpdesc.DescriptorProto {
  m("ChannelRef", [f("channel_id", 1, 3), f("name", 2, 9)])
}

///|
fn subchannel_ref() -> @mpdesc.DescriptorProto {
  m("SubchannelRef", [f("subchannel_id", 7, 3), f("name", 8, 9)])
}

///|
fn socket_ref() -> @mpdesc.DescriptorProto {
  m("SocketRef", [f("socket_id", 3, 3), f("name", 4, 9)])
}

///|
fn server_ref() -> @mpdesc.DescriptorProto {
  m("ServerRef", [f("server_id", 5, 3), f("name", 6, 9)])
}

///|
fn connectivity_state() -> @mpdesc.DescriptorProto {
  m(
    "ChannelConnectivityState",
    [
      f(
        "state",
        1,
        14,
        type_name=".grpc.channelz.v1.ChannelConnectivityState.State",
      ),
    ],
    enums=[
      e("State", [
        v("UNKNOWN", 0),
        v("IDLE", 1),
        v("CONNECTING", 2),
        v("READY", 3),
        v("TRANSIENT_FAILURE", 4),
        v("SHUTDOWN", 5),
      ]),
    ],
  )
}

///|
fn trace_event() -> @mpdesc.DescriptorProto {
  m(
    "ChannelTraceEvent",
    [
      f("description", 1, 9),
      f(
        "severity",
        2,
        14,
        type_name=".grpc.channelz.v1.ChannelTraceEvent.Severity",
      ),
      f("timestamp", 3, 11, type_name=".google.protobuf.Timestamp"),
      f("channel_ref", 4, 11, type_name=".grpc.channelz.v1.ChannelRef", oneof=0),
      f(
        "subchannel_ref",
        5,
        11,
        type_name=".grpc.channelz.v1.SubchannelRef",
        oneof=0,
      ),
    ],
    enums=[
      e("Severity", [
        v("CT_UNKNOWN", 0),
        v("CT_INFO", 1),
        v("CT_WARNING", 2),
        v("CT_ERROR", 3),
      ]),
    ],
    oneofs=["child_ref"],
  )
}

///|
fn channel_trace() -> @mpdesc.DescriptorProto {
  m("ChannelTrace", [
    f("num_events_logged", 1, 3),
    f("creation_timestamp", 2, 11, type_name=".google.protobuf.Timestamp"),
    f("events", 3, 11, label=3, type_name=".grpc.channelz.v1.ChannelTraceEvent"),
  ])
}

///|
fn channel_data() -> @mpdesc.DescriptorProto {
  m("ChannelData", [
    f("state", 1, 11, type_name=".grpc.channelz.v1.ChannelConnectivityState"),
    f("target", 2, 9),
    f("trace", 3, 11, type_name=".grpc.channelz.v1.ChannelTrace"),
    f("calls_started", 4, 3),
    f("calls_succeeded", 5, 3),
    f("calls_failed", 6, 3),
    f(
      "last_call_started_timestamp",
      7,
      11,
      type_name=".google.protobuf.Timestamp",
    ),
    f("max_connections_per_subchannel", 8, 13),
  ])
}

///|
fn channel() -> @mpdesc.DescriptorProto {
  m("Channel", [
    f("ref", 1, 11, type_name=".grpc.channelz.v1.ChannelRef"),
    f("data", 2, 11, type_name=".grpc.channelz.v1.ChannelData"),
    f("channel_ref", 3, 11, label=3, type_name=".grpc.channelz.v1.ChannelRef"),
    f(
      "subchannel_ref",
      4,
      11,
      label=3,
      type_name=".grpc.channelz.v1.SubchannelRef",
    ),
    f("socket_ref", 5, 11, label=3, type_name=".grpc.channelz.v1.SocketRef"),
  ])
}

///|
fn subchannel() -> @mpdesc.DescriptorProto {
  m("Subchannel", [
    f("ref", 1, 11, type_name=".grpc.channelz.v1.SubchannelRef"),
    f("data", 2, 11, type_name=".grpc.channelz.v1.ChannelData"),
    f("channel_ref", 3, 11, label=3, type_name=".grpc.channelz.v1.ChannelRef"),
    f(
      "subchannel_ref",
      4,
      11,
      label=3,
      type_name=".grpc.channelz.v1.SubchannelRef",
    ),
    f("socket_ref", 5, 11, label=3, type_name=".grpc.channelz.v1.SocketRef"),
  ])
}

///|
fn server_data() -> @mpdesc.DescriptorProto {
  m("ServerData", [
    f("trace", 1, 11, type_name=".grpc.channelz.v1.ChannelTrace"),
    f("calls_started", 2, 3),
    f("calls_succeeded", 3, 3),
    f("calls_failed", 4, 3),
    f(
      "last_call_started_timestamp",
      5,
      11,
      type_name=".google.protobuf.Timestamp",
    ),
  ])
}

///|
fn server() -> @mpdesc.DescriptorProto {
  m("Server", [
    f("ref", 1, 11, type_name=".grpc.channelz.v1.ServerRef"),
    f("data", 2, 11, type_name=".grpc.channelz.v1.ServerData"),
    f("listen_socket", 3, 11, label=3, type_name=".grpc.channelz.v1.SocketRef"),
  ])
}

///|
fn socket_data() -> @mpdesc.DescriptorProto {
  let ts = ".google.protobuf.Timestamp"
  m("SocketData", [
    f("streams_started", 1, 3),
    f("streams_succeeded", 2, 3),
    f("streams_failed", 3, 3),
    f("messages_sent", 4, 3),
    f("messages_received", 5, 3),
    f("keep_alives_sent", 6, 3),
    f("last_local_stream_created_timestamp", 7, 11, type_name=ts),
    f("last_remote_stream_created_timestamp", 8, 11, type_name=ts),
    f("last_message_sent_timestamp", 9, 11, type_name=ts),
    f("last_message_received_timestamp", 10, 11, type_name=ts),
    f(
      "local_flow_control_window",
      11,
      11,
      type_name=".google.protobuf.Int64Value",
    ),
    f(
      "remote_flow_control_window",
      12,
      11,
      type_name=".google.protobuf.Int64Value",
    ),
    f("option", 13, 11, label=3, type_name=".grpc.channelz.v1.SocketOption"),
    f("received_goaway_error", 14, 11, type_name=".google.protobuf.UInt32Value"),
    f("peer_max_concurrent_streams", 15, 13),
  ])
}

///|
fn address() -> @mpdesc.DescriptorProto {
  m(
    "Address",
    [
      f(
        "tcpip_address",
        1,
        11,
        type_name=".grpc.channelz.v1.Address.TcpIpAddress",
        oneof=0,
      ),
      f(
        "uds_address",
        2,
        11,
        type_name=".grpc.channelz.v1.Address.UdsAddress",
        oneof=0,
      ),
      f(
        "other_address",
        3,
        11,
        type_name=".grpc.channelz.v1.Address.OtherAddress",
        oneof=0,
      ),
    ],
    nested=[
      m("TcpIpAddress", [f("ip_address", 1, 12), f("port", 2, 5)]),
      m("UdsAddress", [f("filename", 1, 9)]),
      m("OtherAddress", [
        f("name", 1, 9),
        f("value", 2, 11, type_name=".google.protobuf.Any"),
      ]),
    ],
    oneofs=["address"],
  )
}

///|
fn security() -> @mpdesc.DescriptorProto {
  m(
    "Security",
    [
      f("tls", 1, 11, type_name=".grpc.channelz.v1.Security.Tls", oneof=0),
      f(
        "other",
        2,
        11,
        type_name=".grpc.channelz.v1.Security.OtherSecurity",
        oneof=0,
      ),
    ],
    nested=[
      m(
        "Tls",
        [
          f("standard_name", 1, 9, oneof=0),
          f("other_name", 2, 9, oneof=0),
          f("local_certificate", 3, 12),
          f("remote_certificate", 4, 12),
        ],
        oneofs=["cipher_suite"],
      ),
      m("OtherSecurity", [
        f("name", 1, 9),
        f("value", 2, 11, type_name=".google.protobuf.Any"),
      ]),
    ],
    oneofs=["model"],
  )
}

///|
fn socket_option() -> @mpdesc.DescriptorProto {
  m("SocketOption", [
    f("name", 1, 9),
    f("value", 2, 9),
    f("additional", 3, 11, type_name=".google.protobuf.Any"),
  ])
}

///|
fn socket_option_timeout() -> @mpdesc.DescriptorProto {
  m("SocketOptionTimeout", [
    f("duration", 1, 11, type_name=".google.protobuf.Duration"),
  ])
}

///|
fn socket_option_linger() -> @mpdesc.DescriptorProto {
  m("SocketOptionLinger", [
    f("active", 1, 8),
    f("duration", 2, 11, type_name=".google.protobuf.Duration"),
  ])
}

///|
fn socket_option_tcp_info() -> @mpdesc.DescriptorProto {
  let names = [
    "tcpi_state", "tcpi_ca_state", "tcpi_retransmits", "tcpi_probes", "tcpi_backoff",
    "tcpi_options", "tcpi_snd_wscale", "tcpi_rcv_wscale", "tcpi_rto", "tcpi_ato",
    "tcpi_snd_mss", "tcpi_rcv_mss", "tcpi_unacked", "tcpi_sacked", "tcpi_lost", "tcpi_retrans",
    "tcpi_fackets", "tcpi_last_data_sent", "tcpi_last_ack_sent", "tcpi_last_data_recv",
    "tcpi_last_ack_recv", "tcpi_pmtu", "tcpi_rcv_ssthresh", "tcpi_rtt", "tcpi_rttvar",
    "tcpi_snd_ssthresh", "tcpi_snd_cwnd", "tcpi_advmss", "tcpi_reordering",
  ]
  let fields : Array[@mpdesc.FieldDescriptorProto] = []
  let mut number = 1
  for name in names {
    fields.push(f(name, number, 13))
    number = number + 1
  }
  m("SocketOptionTcpInfo", fields)
}

///|
fn socket() -> @mpdesc.DescriptorProto {
  m("Socket", [
    f("ref", 1, 11, type_name=".grpc.channelz.v1.SocketRef"),
    f("data", 2, 11, type_name=".grpc.channelz.v1.SocketData"),
    f("local", 3, 11, type_name=".grpc.channelz.v1.Address"),
    f("remote", 4, 11, type_name=".grpc.channelz.v1.Address"),
    f("security", 5, 11, type_name=".grpc.channelz.v1.Security"),
    f("remote_name", 6, 9),
  ])
}

///|
fn top_channels_request() -> @mpdesc.DescriptorProto {
  m("GetTopChannelsRequest", [
    f("start_channel_id", 1, 3),
    f("max_results", 2, 3),
  ])
}

///|
fn top_channels_response() -> @mpdesc.DescriptorProto {
  m("GetTopChannelsResponse", [
    f("channel", 1, 11, label=3, type_name=".grpc.channelz.v1.Channel"),
    f("end", 2, 8),
  ])
}

///|
fn servers_request() -> @mpdesc.DescriptorProto {
  m("GetServersRequest", [f("start_server_id", 1, 3), f("max_results", 2, 3)])
}

///|
fn servers_response() -> @mpdesc.DescriptorProto {
  m("GetServersResponse", [
    f("server", 1, 11, label=3, type_name=".grpc.channelz.v1.Server"),
    f("end", 2, 8),
  ])
}

///|
fn server_request() -> @mpdesc.DescriptorProto {
  m("GetServerRequest", [f("server_id", 1, 3)])
}

///|
fn server_response() -> @mpdesc.DescriptorProto {
  m("GetServerResponse", [
    f("server", 1, 11, type_name=".grpc.channelz.v1.Server"),
  ])
}

///|
fn server_sockets_request() -> @mpdesc.DescriptorProto {
  m("GetServerSocketsRequest", [
    f("server_id", 1, 3),
    f("start_socket_id", 2, 3),
    f("max_results", 3, 3),
  ])
}

///|
fn server_sockets_response() -> @mpdesc.DescriptorProto {
  m("GetServerSocketsResponse", [
    f("socket_ref", 1, 11, label=3, type_name=".grpc.channelz.v1.SocketRef"),
    f("end", 2, 8),
  ])
}

///|
fn channel_request() -> @mpdesc.DescriptorProto {
  m("GetChannelRequest", [f("channel_id", 1, 3)])
}

///|
fn channel_response() -> @mpdesc.DescriptorProto {
  m("GetChannelResponse", [
    f("channel", 1, 11, type_name=".grpc.channelz.v1.Channel"),
  ])
}

///|
fn subchannel_request() -> @mpdesc.DescriptorProto {
  m("GetSubchannelRequest", [f("subchannel_id", 1, 3)])
}

///|
fn subchannel_response() -> @mpdesc.DescriptorProto {
  m("GetSubchannelResponse", [
    f("subchannel", 1, 11, type_name=".grpc.channelz.v1.Subchannel"),
  ])
}

///|
fn socket_request() -> @mpdesc.DescriptorProto {
  m("GetSocketRequest", [f("socket_id", 1, 3), f("summary", 2, 8)])
}

///|
fn socket_response() -> @mpdesc.DescriptorProto {
  m("GetSocketResponse", [
    f("socket", 1, 11, type_name=".grpc.channelz.v1.Socket"),
  ])
}

///|
fn channelz_service() -> @mpdesc.ServiceDescriptorProto {
  let methods : Array[@mpdesc.MethodDescriptorProto] = [
    {
      name: "GetTopChannels",
      input_type: ".grpc.channelz.v1.GetTopChannelsRequest",
      output_type: ".grpc.channelz.v1.GetTopChannelsResponse",
      client_streaming: false,
      server_streaming: false,
    },
    {
      name: "GetServers",
      input_type: ".grpc.channelz.v1.GetServersRequest",
      output_type: ".grpc.channelz.v1.GetServersResponse",
      client_streaming: false,
      server_streaming: false,
    },
    {
      name: "GetServer",
      input_type: ".grpc.channelz.v1.GetServerRequest",
      output_type: ".grpc.channelz.v1.GetServerResponse",
      client_streaming: false,
      server_streaming: false,
    },
    {
      name: "GetServerSockets",
      input_type: ".grpc.channelz.v1.GetServerSocketsRequest",
      output_type: ".grpc.channelz.v1.GetServerSocketsResponse",
      client_streaming: false,
      server_streaming: false,
    },
    {
      name: "GetChannel",
      input_type: ".grpc.channelz.v1.GetChannelRequest",
      output_type: ".grpc.channelz.v1.GetChannelResponse",
      client_streaming: false,
      server_streaming: false,
    },
    {
      name: "GetSubchannel",
      input_type: ".grpc.channelz.v1.GetSubchannelRequest",
      output_type: ".grpc.channelz.v1.GetSubchannelResponse",
      client_streaming: false,
      server_streaming: false,
    },
    {
      name: "GetSocket",
      input_type: ".grpc.channelz.v1.GetSocketRequest",
      output_type: ".grpc.channelz.v1.GetSocketResponse",
      client_streaming: false,
      server_streaming: false,
    },
  ]
  { name: "Channelz", methods, }
}

///|
/// The `grpc/channelz/v1/channelz.proto` descriptor: every message, the two nested
/// enums, the three oneofs, and the seven methods of `Channelz`.
pub fn descriptor() -> @mpreflect.FileDescriptor {
  let proto = @mpdesc.FileDescriptorProto::{
    name: "grpc/channelz/v1/channelz.proto",
    package_name: "grpc.channelz.v1",
    syntax: "proto3",
    dependency: [
      "google/protobuf/any.proto", "google/protobuf/duration.proto", "google/protobuf/timestamp.proto",
      "google/protobuf/wrappers.proto",
    ],
    message_type: [
      channel(),
      subchannel(),
      connectivity_state(),
      channel_data(),
      trace_event(),
      channel_trace(),
      channel_ref(),
      subchannel_ref(),
      socket_ref(),
      server_ref(),
      server(),
      server_data(),
      socket(),
      socket_data(),
      address(),
      security(),
      socket_option(),
      socket_option_timeout(),
      socket_option_linger(),
      socket_option_tcp_info(),
      top_channels_request(),
      top_channels_response(),
      servers_request(),
      servers_response(),
      server_request(),
      server_response(),
      server_sockets_request(),
      server_sockets_response(),
      channel_request(),
      channel_response(),
      subchannel_request(),
      subchannel_response(),
      socket_request(),
      socket_response(),
    ],
    service: [channelz_service()],
    enum_type: [],
    extension: [],
    public_dependency: [],
    edition: None,
    features: @mpdesc.features_auto,
    options: [],
  }
  @mpdesc.build_file(proto) catch {
    _ => abort("moonproto: channelz descriptor failed")
  }
}
