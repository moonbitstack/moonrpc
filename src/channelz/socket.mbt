///|
fn Server::to_bytes(self : Server) -> Bytes {
  let w = @pb.Writer::new()
  w.message_(1, self.reference.to_bytes())
  let data = @pb.Writer::new()
  if self.calls_started != 0L {
    data.int64(2, self.calls_started)
  }
  if self.calls_succeeded != 0L {
    data.int64(3, self.calls_succeeded)
  }
  if self.calls_failed != 0L {
    data.int64(4, self.calls_failed)
  }
  match self.last_call_ms {
    Some(ms) => data.message_(5, timestamp_to_bytes(ms))
    None => ()
  }
  w.message_(2, data.to_bytes())
  for s in self.listen_sockets {
    w.message_(3, s.to_bytes())
  }
  w.to_bytes()
}

///|
fn Socket::to_bytes(self : Socket) -> Bytes {
  let w = @pb.Writer::new()
  w.message_(1, self.reference.to_bytes())
  let data = @pb.Writer::new()
  if self.streams_started != 0L {
    data.int64(1, self.streams_started)
  }
  if self.streams_succeeded != 0L {
    data.int64(2, self.streams_succeeded)
  }
  if self.streams_failed != 0L {
    data.int64(3, self.streams_failed)
  }
  if self.messages_sent != 0L {
    data.int64(4, self.messages_sent)
  }
  if self.messages_received != 0L {
    data.int64(5, self.messages_received)
  }
  w.message_(2, data.to_bytes())
  if self.address != "" {
    w.message_(3, address_to_bytes(self.address))
  }
  w.to_bytes()
}

///|
/// An `Address` with a `tcpip_address`: the host as four IPv4 octets or sixteen IPv6
/// bytes when it is a literal address, and the port. A host that is not an IP literal
/// keeps an empty address and the port, which is what a name-resolved target looks like.
fn address_to_bytes(address : String) -> Bytes {
  let (host, port) = split_host_port(address)
  let tcp = @pb.Writer::new()
  match parse_ip_bytes(host) {
    Some(ip) => tcp.bytes_(1, ip)
    None => ()
  }
  tcp.int32(2, port)
  let w = @pb.Writer::new()
  w.message_(1, tcp.to_bytes())
  w.to_bytes()
}

///|
fn split_host_port(address : String) -> (String, Int32) {
  let mut cut = -1
  let mut i = 0
  for ch in address {
    if ch == ':' {
      cut = i
    }
    i = i + 1
  }
  if cut < 0 {
    return (address, 0)
  }
  let host = address.exact_view(end=cut).to_owned()
  let port_text = address.exact_view(start=cut + 1).to_owned()
  let port = @string.parse_int(port_text[:]) catch { _ => 0 }
  (host, port)
}

///|
fn parse_ip_bytes(host : String) -> Bytes? {
  let trimmed = if host.has_prefix("[") && host.has_suffix("]") {
    host.exact_view(start=1, end=host.length() - 1)
  } else {
    host[:]
  }
  let addr = @moonip.Addr::parse(trimmed) catch { _ => return None }
  Some(addr.encode())
}

// -- requests ---------------------------------------------------------------

///|
pub(all) struct GetTopChannelsRequest {
  start_channel_id : Int64
  max_results : Int64
}

///|
pub fn GetTopChannelsRequest::encode(self : GetTopChannelsRequest) -> Bytes {
  let w = @pb.Writer::new()
  if self.start_channel_id != 0L {
    w.int64(1, self.start_channel_id)
  }
  if self.max_results != 0L {
    w.int64(2, self.max_results)
  }
  w.to_bytes()
}

///|
pub fn GetTopChannelsRequest::decode(
  b : Bytes,
) -> GetTopChannelsRequest raise @mpwire.Refused {
  let r = @pb.Reader::new(b)
  let start : Ref[Int64] = Ref(0L)
  let max : Ref[Int64] = Ref(0L)
  while !r.eof() {
    match r.read_tag() {
      (1, Varint) => start.val = r.read_int64()
      (2, Varint) => max.val = r.read_int64()
      (_, wire) => r.skip(wire)
    }
  }
  { start_channel_id: start.val, max_results: max.val, }
}

///|
pub(all) struct GetServersRequest {
  start_server_id : Int64
  max_results : Int64
}

///|
pub fn GetServersRequest::encode(self : GetServersRequest) -> Bytes {
  let w = @pb.Writer::new()
  if self.start_server_id != 0L {
    w.int64(1, self.start_server_id)
  }
  if self.max_results != 0L {
    w.int64(2, self.max_results)
  }
  w.to_bytes()
}

///|
pub fn GetServersRequest::decode(
  b : Bytes,
) -> GetServersRequest raise @mpwire.Refused {
  let r = @pb.Reader::new(b)
  let start : Ref[Int64] = Ref(0L)
  let max : Ref[Int64] = Ref(0L)
  while !r.eof() {
    match r.read_tag() {
      (1, Varint) => start.val = r.read_int64()
      (2, Varint) => max.val = r.read_int64()
      (_, wire) => r.skip(wire)
    }
  }
  { start_server_id: start.val, max_results: max.val, }
}

///|
pub(all) struct GetServerRequest {
  server_id : Int64
}

///|
pub fn GetServerRequest::encode(self : GetServerRequest) -> Bytes {
  let w = @pb.Writer::new()
  if self.server_id != 0L {
    w.int64(1, self.server_id)
  }
  w.to_bytes()
}

///|
pub fn GetServerRequest::decode(
  b : Bytes,
) -> GetServerRequest raise @mpwire.Refused {
  let r = @pb.Reader::new(b)
  let id : Ref[Int64] = Ref(0L)
  while !r.eof() {
    match r.read_tag() {
      (1, Varint) => id.val = r.read_int64()
      (_, wire) => r.skip(wire)
    }
  }
  { server_id: id.val, }
}

///|
pub(all) struct GetServerSocketsRequest {
  server_id : Int64
  start_socket_id : Int64
  max_results : Int64
}

///|
pub fn GetServerSocketsRequest::encode(self : GetServerSocketsRequest) -> Bytes {
  let w = @pb.Writer::new()
  if self.server_id != 0L {
    w.int64(1, self.server_id)
  }
  if self.start_socket_id != 0L {
    w.int64(2, self.start_socket_id)
  }
  if self.max_results != 0L {
    w.int64(3, self.max_results)
  }
  w.to_bytes()
}

///|
pub fn GetServerSocketsRequest::decode(
  b : Bytes,
) -> GetServerSocketsRequest raise @mpwire.Refused {
  let r = @pb.Reader::new(b)
  let server : Ref[Int64] = Ref(0L)
  let start : Ref[Int64] = Ref(0L)
  let max : Ref[Int64] = Ref(0L)
  while !r.eof() {
    match r.read_tag() {
      (1, Varint) => server.val = r.read_int64()
      (2, Varint) => start.val = r.read_int64()
      (3, Varint) => max.val = r.read_int64()
      (_, wire) => r.skip(wire)
    }
  }
  { server_id: server.val, start_socket_id: start.val, max_results: max.val, }
}

///|
pub(all) struct GetChannelRequest {
  channel_id : Int64
}
