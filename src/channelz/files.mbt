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
