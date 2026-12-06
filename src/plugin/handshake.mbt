///|
/// HashiCorp go-plugin compatible handshake, process configuration, and
/// round-robin multi-worker selector.
#derive(Eq, Debug)
pub(all) suberror Refused {
  InvalidHandshake(String)
  UnsupportedCoreVersion(Int32)
  UnsupportedAppVersion(Int32)
  EmptyPool
  NoHealthyWorker
}

///|
#derive(Eq, Debug)
pub(all) enum Protocol {
  Grpc
  NetRpc
}

///|
pub fn Protocol::code(self : Protocol) -> String {
  match self {
    Grpc => "grpc"
    NetRpc => "netrpc"
  }
}

///|
pub fn Protocol::of(s : StringView) -> Protocol raise Refused {
  match s.to_owned() {
    "grpc" => Grpc
    "netrpc" => NetRpc
    _ => raise InvalidHandshake("unknown protocol: " + s.to_owned())
  }
}

///|
#derive(Eq, Debug)
pub(all) struct HandshakeConfig {
  protocol_version : Int32
  magic_cookie_key : String
  magic_cookie_value : String
  app_protocol_version : Int32
}

///|
pub let handshake_config : HandshakeConfig = {
  protocol_version: 1,
  magic_cookie_key: "MOONRPC_PLUGIN_MAGIC_COOKIE",
  magic_cookie_value: "moonrpc-plugin-v1",
  app_protocol_version: 1,
}

///|
#derive(Eq, Debug)
pub(all) struct Handshake {
  core_version : Int32
  app_version : Int32
  network : String
  addr : String
  protocol : Protocol
  server_cert : String?
}

///|
/// Format as the go-plugin stdout handshake line:
/// `CORE|APP|NETWORK|ADDR|PROTOCOL[|BASE64_DER_CERT]`.
pub fn Handshake::encode(self : Handshake) -> String {
  let base = self.core_version.to_string() +
    "|" +
    self.app_version.to_string() +
    "|" +
    self.network +
    "|" +
    self.addr +
    "|" +
    self.protocol.code()
  match self.server_cert {
    Some(cert) => base + "|" + cert
    None => base
  }
}

///|
fn parse_int32(s : StringView) -> Int32 raise Refused {
  let raw = s.to_owned()
  if raw.length() == 0 {
    raise InvalidHandshake("empty integer field")
  }
  let mut acc : Int32 = 0
  for i in 0..<raw.length() {
    let ch = raw[i].to_int()
    if ch < '0'.to_int() || ch > '9'.to_int() {
      raise InvalidHandshake("non-digit in version: " + raw)
    }
    acc = acc * 10 + (ch - '0'.to_int())
  }
  acc
}

///|
pub fn Handshake::parse(
  line : StringView,
  config~ : HandshakeConfig = handshake_config,
) -> Handshake raise Refused {
  let clean = line.to_owned().trim(chars=" \t\r\n").to_owned()
  let parts : Array[String] = clean.split("|").map(p => p.to_owned()).collect()
  if parts.length() != 5 && parts.length() != 6 {
    raise InvalidHandshake("expected 5 or 6 pipe-delimited fields")
  }
  let core_version = parse_int32(parts[0])
  if core_version != config.protocol_version {
    raise UnsupportedCoreVersion(core_version)
  }
  let app_version = parse_int32(parts[1])
  if app_version != config.app_protocol_version {
    raise UnsupportedAppVersion(app_version)
  }
  let network = parts[2]
  let addr = parts[3]
  if network.length() == 0 || addr.length() == 0 {
    raise InvalidHandshake("empty network or address")
  }
  let protocol = Protocol::of(parts[4])
  let server_cert = if parts.length() == 6 && parts[5].length() > 0 {
    Some(parts[5])
  } else {
    None
  }
  { core_version, app_version, network, addr, protocol, server_cert, }
}

///|
/// Parse `(host, port)` from an address string such as `"127.0.0.1:12000"`.
pub fn split_host_port(addr : StringView) -> (String, Int32) raise Refused {
  let s = addr.to_owned()
  let mut split_at = -1
  for i in 0..<s.length() {
    if s[i] == ':' {
      split_at = i
    }
  }
  if split_at <= 0 || split_at + 1 >= s.length() {
    raise InvalidHandshake("invalid host:port address: " + s)
  }
  let host = s.unsafe_substring(start=0, end=split_at)
  let port = parse_int32(s.unsafe_substring(start=split_at + 1, end=s.length()))
  (host, port)
}

///|
/// Round-robin selector across N worker endpoints with per-worker health state.
pub struct WorkerSelector {
  addrs : Array[String]
  healthy : Array[Bool]
  mut cursor : Int32
}

///|
pub fn WorkerSelector::new(
  addrs : Array[String],
) -> WorkerSelector raise Refused {
  if addrs.length() == 0 {
    raise EmptyPool
  }
  let healthy = Array::make(addrs.length(), true)
  { addrs, healthy, cursor: 0, }
}

///|
pub fn WorkerSelector::len(self : WorkerSelector) -> Int32 {
  self.addrs.length()
}

///|
pub fn WorkerSelector::set_healthy(
  self : WorkerSelector,
  index : Int32,
  ok : Bool,
) -> Unit {
  if index >= 0 && index < self.healthy.length() {
    self.healthy[index] = ok
  }
}

///|
pub fn WorkerSelector::next(
  self : WorkerSelector,
) -> (Int32, String) raise Refused {
  let n = self.addrs.length()
  for step in 0..<n {
    let idx = (self.cursor + step) % n
    if self.healthy[idx] {
      self.cursor = (idx + 1) % n
      return (idx, self.addrs[idx])
    }
  }
  raise NoHealthyWorker
}
