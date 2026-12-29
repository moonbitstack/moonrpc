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
