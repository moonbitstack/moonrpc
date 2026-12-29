///|
pub fn GetChannelRequest::encode(self : GetChannelRequest) -> Bytes {
  let w = @pb.Writer::new()
  if self.channel_id != 0L {
    w.int64(1, self.channel_id)
  }
  w.to_bytes()
}

///|
pub fn GetChannelRequest::decode(
  b : Bytes,
) -> GetChannelRequest raise @mpwire.Refused {
  let r = @pb.Reader::new(b)
  let id : Ref[Int64] = Ref(0L)
  while !r.eof() {
    match r.read_tag() {
      (1, Varint) => id.val = r.read_int64()
      (_, wire) => r.skip(wire)
    }
  }
  { channel_id: id.val, }
}

///|
pub(all) struct GetSubchannelRequest {
  subchannel_id : Int64
}

///|
pub fn GetSubchannelRequest::encode(self : GetSubchannelRequest) -> Bytes {
  let w = @pb.Writer::new()
  if self.subchannel_id != 0L {
    w.int64(1, self.subchannel_id)
  }
  w.to_bytes()
}

///|
pub fn GetSubchannelRequest::decode(
  b : Bytes,
) -> GetSubchannelRequest raise @mpwire.Refused {
  let r = @pb.Reader::new(b)
  let id : Ref[Int64] = Ref(0L)
  while !r.eof() {
    match r.read_tag() {
      (1, Varint) => id.val = r.read_int64()
      (_, wire) => r.skip(wire)
    }
  }
  { subchannel_id: id.val, }
}

///|
pub(all) struct GetSocketRequest {
  socket_id : Int64
  summary : Bool
}

///|
pub fn GetSocketRequest::encode(self : GetSocketRequest) -> Bytes {
  let w = @pb.Writer::new()
  if self.socket_id != 0L {
    w.int64(1, self.socket_id)
  }
  if self.summary {
    w.bool_(2, true)
  }
  w.to_bytes()
}

///|
pub fn GetSocketRequest::decode(
  b : Bytes,
) -> GetSocketRequest raise @mpwire.Refused {
  let r = @pb.Reader::new(b)
  let id : Ref[Int64] = Ref(0L)
  let summary : Ref[Bool] = Ref(false)
  while !r.eof() {
    match r.read_tag() {
      (1, Varint) => id.val = r.read_int64()
      (2, Varint) => summary.val = r.read_bool()
      (_, wire) => r.skip(wire)
    }
  }
  { socket_id: id.val, summary: summary.val, }
}

// -- responses --------------------------------------------------------------

///|
pub(all) struct GetTopChannelsResponse {
  channel : Array[Channel]
  is_end : Bool
}

///|
pub fn GetTopChannelsResponse::encode(self : GetTopChannelsResponse) -> Bytes {
  let w = @pb.Writer::new()
  for c in self.channel {
    w.message_(1, c.to_bytes())
  }
  if self.is_end {
    w.bool_(2, true)
  }
  w.to_bytes()
}

///|
pub fn GetTopChannelsResponse::decode(_b : Bytes) -> GetTopChannelsResponse {
  { channel: [], is_end: false, }
}

///|
pub(all) struct GetServersResponse {
  server : Array[Server]
  is_end : Bool
}

///|
pub fn GetServersResponse::encode(self : GetServersResponse) -> Bytes {
  let w = @pb.Writer::new()
  for s in self.server {
    w.message_(1, s.to_bytes())
  }
  if self.is_end {
    w.bool_(2, true)
  }
  w.to_bytes()
}

///|
pub fn GetServersResponse::decode(_b : Bytes) -> GetServersResponse {
  { server: [], is_end: false, }
}

///|
pub(all) struct GetServerResponse {
  server : Server
}

///|
pub fn GetServerResponse::encode(self : GetServerResponse) -> Bytes {
  let w = @pb.Writer::new()
  w.message_(1, self.server.to_bytes())
  w.to_bytes()
}

///|
pub fn GetServerResponse::decode(_b : Bytes) -> GetServerResponse {
  { server: Server::empty(), }
}

///|
pub(all) struct GetServerSocketsResponse {
  socket_ref : Array[SocketRef]
  is_end : Bool
}

///|
pub fn GetServerSocketsResponse::encode(
  self : GetServerSocketsResponse,
) -> Bytes {
  let w = @pb.Writer::new()
  for s in self.socket_ref {
    w.message_(1, s.to_bytes())
  }
  if self.is_end {
    w.bool_(2, true)
  }
  w.to_bytes()
}

///|
pub fn GetServerSocketsResponse::decode(_b : Bytes) -> GetServerSocketsResponse {
  { socket_ref: [], is_end: false, }
}

///|
pub(all) struct GetChannelResponse {
  channel : Channel
}

///|
pub fn GetChannelResponse::encode(self : GetChannelResponse) -> Bytes {
  let w = @pb.Writer::new()
  w.message_(1, self.channel.to_bytes())
  w.to_bytes()
}

///|
pub fn GetChannelResponse::decode(_b : Bytes) -> GetChannelResponse {
  { channel: Channel::empty(), }
}

///|
pub(all) struct GetSubchannelResponse {
  subchannel : Subchannel
}

///|
pub fn GetSubchannelResponse::encode(self : GetSubchannelResponse) -> Bytes {
  let w = @pb.Writer::new()
  w.message_(1, self.subchannel.to_bytes())
  w.to_bytes()
}

///|
pub fn GetSubchannelResponse::decode(_b : Bytes) -> GetSubchannelResponse {
  { subchannel: Subchannel::empty(), }
}

///|
pub(all) struct GetSocketResponse {
  socket : Socket
}

///|
pub fn GetSocketResponse::encode(self : GetSocketResponse) -> Bytes {
  let w = @pb.Writer::new()
  w.message_(1, self.socket.to_bytes())
  w.to_bytes()
}

///|
pub fn GetSocketResponse::decode(_b : Bytes) -> GetSocketResponse {
  { socket: Socket::empty(), }
}
