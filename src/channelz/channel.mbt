// The channelz messages the service reads and writes. Each response is encoded from
// the registry's snapshot; each request decodes only the fields the service uses.
// The field numbers are the canonical channelz ones (see `descriptor.mbt`).

///|
pub(all) struct ChannelRef {
  id : Int64
  name : String
}

///|
pub(all) struct SubchannelRef {
  id : Int64
  name : String
}

///|
pub(all) struct SocketRef {
  id : Int64
  name : String
}

///|
pub(all) struct ServerRef {
  id : Int64
  name : String
}

///|
pub(all) struct Channel {
  reference : ChannelRef
  state : Int32
  target : String
  calls_started : Int64
  calls_succeeded : Int64
  calls_failed : Int64
  last_call_ms : Int64?
  channel_refs : Array[ChannelRef]
  subchannel_refs : Array[SubchannelRef]
  socket_refs : Array[SocketRef]
}

///|
pub fn Channel::empty() -> Channel {
  {
    reference: { id: 0L, name: "", },
    state: 0,
    target: "",
    calls_started: 0L,
    calls_succeeded: 0L,
    calls_failed: 0L,
    last_call_ms: None,
    channel_refs: [],
    subchannel_refs: [],
    socket_refs: [],
  }
}

///|
pub(all) struct Subchannel {
  reference : SubchannelRef
  state : Int32
  target : String
  calls_started : Int64
  calls_succeeded : Int64
  calls_failed : Int64
  channel_refs : Array[ChannelRef]
  subchannel_refs : Array[SubchannelRef]
  socket_refs : Array[SocketRef]
}

///|
pub fn Subchannel::empty() -> Subchannel {
  {
    reference: { id: 0L, name: "", },
    state: 0,
    target: "",
    calls_started: 0L,
    calls_succeeded: 0L,
    calls_failed: 0L,
    channel_refs: [],
    subchannel_refs: [],
    socket_refs: [],
  }
}

///|
pub(all) struct Server {
  reference : ServerRef
  calls_started : Int64
  calls_succeeded : Int64
  calls_failed : Int64
  last_call_ms : Int64?
  listen_sockets : Array[SocketRef]
}

///|
pub fn Server::empty() -> Server {
  {
    reference: { id: 0L, name: "", },
    calls_started: 0L,
    calls_succeeded: 0L,
    calls_failed: 0L,
    last_call_ms: None,
    listen_sockets: [],
  }
}

///|
pub(all) struct Socket {
  reference : SocketRef
  address : String
  streams_started : Int64
  streams_succeeded : Int64
  streams_failed : Int64
  messages_sent : Int64
  messages_received : Int64
}

///|
pub fn Socket::empty() -> Socket {
  {
    reference: { id: 0L, name: "", },
    address: "",
    streams_started: 0L,
    streams_succeeded: 0L,
    streams_failed: 0L,
    messages_sent: 0L,
    messages_received: 0L,
  }
}

///|
fn ChannelRef::to_bytes(self : ChannelRef) -> Bytes {
  let w = @pb.Writer::new()
  w.int64(1, self.id)
  if self.name != "" {
    w.string_(2, self.name)
  }
  w.to_bytes()
}

///|
fn SubchannelRef::to_bytes(self : SubchannelRef) -> Bytes {
  let w = @pb.Writer::new()
  w.int64(7, self.id)
  if self.name != "" {
    w.string_(8, self.name)
  }
  w.to_bytes()
}

///|
fn SocketRef::to_bytes(self : SocketRef) -> Bytes {
  let w = @pb.Writer::new()
  w.int64(3, self.id)
  if self.name != "" {
    w.string_(4, self.name)
  }
  w.to_bytes()
}

///|
fn ServerRef::to_bytes(self : ServerRef) -> Bytes {
  let w = @pb.Writer::new()
  w.int64(5, self.id)
  if self.name != "" {
    w.string_(6, self.name)
  }
  w.to_bytes()
}

///|
fn timestamp_to_bytes(ms : Int64) -> Bytes {
  let w = @pb.Writer::new()
  w.int64(1, ms / 1000L)
  w.int32(2, (ms % 1000L).to_int() * 1_000_000)
  w.to_bytes()
}

///|
fn Channel::to_bytes(self : Channel) -> Bytes {
  let w = @pb.Writer::new()
  w.message_(1, self.reference.to_bytes())
  w.message_(2, self.data_to_bytes())
  for r in self.channel_refs {
    w.message_(3, r.to_bytes())
  }
  for r in self.subchannel_refs {
    w.message_(4, r.to_bytes())
  }
  for r in self.socket_refs {
    w.message_(5, r.to_bytes())
  }
  w.to_bytes()
}

///|
fn Channel::data_to_bytes(self : Channel) -> Bytes {
  let w = @pb.Writer::new()
  let state = @pb.Writer::new()
  state.enum_(1, self.state)
  w.message_(1, state.to_bytes())
  if self.target != "" {
    w.string_(2, self.target)
  }
  if self.calls_started != 0L {
    w.int64(4, self.calls_started)
  }
  if self.calls_succeeded != 0L {
    w.int64(5, self.calls_succeeded)
  }
  if self.calls_failed != 0L {
    w.int64(6, self.calls_failed)
  }
  match self.last_call_ms {
    Some(ms) => w.message_(7, timestamp_to_bytes(ms))
    None => ()
  }
  w.to_bytes()
}

///|
fn Subchannel::to_bytes(self : Subchannel) -> Bytes {
  let w = @pb.Writer::new()
  w.message_(1, self.reference.to_bytes())
  let data = @pb.Writer::new()
  let state = @pb.Writer::new()
  state.enum_(1, self.state)
  data.message_(1, state.to_bytes())
  if self.target != "" {
    data.string_(2, self.target)
  }
  if self.calls_started != 0L {
    data.int64(4, self.calls_started)
  }
  if self.calls_succeeded != 0L {
    data.int64(5, self.calls_succeeded)
  }
  if self.calls_failed != 0L {
    data.int64(6, self.calls_failed)
  }
  w.message_(2, data.to_bytes())
  for r in self.channel_refs {
    w.message_(3, r.to_bytes())
  }
  for r in self.subchannel_refs {
    w.message_(4, r.to_bytes())
  }
  for r in self.socket_refs {
    w.message_(5, r.to_bytes())
  }
  w.to_bytes()
}
