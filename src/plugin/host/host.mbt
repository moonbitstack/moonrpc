///|
/// Native OS process plugin server & multi-worker host pool (go-plugin style).
pub async fn serve_plugin(
  server : @rpcnet.GrpcServer,
  host~ : String = "127.0.0.1",
  port~ : Int32 = 0,
  config~ : @plugin.HandshakeConfig = @plugin.handshake_config,
) -> Unit {
  let bound = server.bind(host~, port~)
  let actual_port = bound.port()
  let hs : @plugin.Handshake = {
    core_version: config.protocol_version,
    app_version: config.app_protocol_version,
    network: "tcp",
    addr: host + ":" + actual_port.to_string(),
    protocol: @plugin.Grpc,
    server_cert: None,
  }
  println(hs.encode())
  server.serve()
}

///|
/// A spawned child gRPC plugin process connected over loopback TCP.
pub struct PluginProcess {
  proc : @process.Process
  handshake : @plugin.Handshake
  channel : @rpcnet.Channel
}

///|
async fn read_handshake_line(
  reader : @process.ReadFromProcess,
  config : @plugin.HandshakeConfig,
) -> @plugin.Handshake {
  while true {
    match reader.read_until("\n") {
      Some(line) => {
        let trimmed = line.trim(chars=" \t\r\n")
        if trimmed.length() > 0 {
          return @plugin.Handshake::parse(trimmed, config~)
        }
      }
      None =>
        raise @plugin.InvalidHandshake("plugin process exited before handshake")
    }
  }
  raise @plugin.InvalidHandshake("unreachable")
}

///|
pub async fn PluginProcess::spawn(
  group : @async.TaskGroup[Unit],
  command : StringView,
  args : ArrayView[String],
  config~ : @plugin.HandshakeConfig = @plugin.handshake_config,
) -> PluginProcess {
  let (read_out, stdout_out) = @process.read_from_process()
  let env : Map[String, String] = Map([])
  env[config.magic_cookie_key] = config.magic_cookie_value
  let proc = @process.spawn(
    group,
    command,
    args,
    extra_env=env,
    inherit_env=true,
    stdout=stdout_out,
  )
  let handshake = read_handshake_line(read_out, config)
  read_out.close()
  let (host, port) = @plugin.split_host_port(handshake.addr)
  let channel = @rpcnet.Channel::connect(host, port)
  { proc, handshake, channel, }
}

///|
pub async fn PluginProcess::unary(
  self : PluginProcess,
  path : String,
  request : Bytes,
  timeout_millis? : Int32,
) -> @client.CallReply {
  self.channel.unary(path, request, timeout_millis?)
}

///|
pub fn PluginProcess::close(self : PluginProcess) -> Unit {
  self.channel.close()
  self.proc.cancel()
}

///|
/// Multi-worker gRPC pool distributing unary RPCs round-robin across N channels
/// (one per OS worker process or local server endpoint) to saturate multi-core CPUs.
pub struct WorkerPool {
  channels : Array[@rpcnet.Channel]
  procs : Array[@process.Process]
  selector : @plugin.WorkerSelector
}

///|
pub async fn WorkerPool::connect(addrs : Array[String]) -> WorkerPool {
  let selector = @plugin.WorkerSelector::new(addrs)
  let channels : Array[@rpcnet.Channel] = []
  for addr in addrs {
    let (host, port) = @plugin.split_host_port(addr)
    channels.push(@rpcnet.Channel::connect(host, port))
  }
  { channels, procs: [], selector, }
}

///|
pub async fn WorkerPool::spawn(
  group : @async.TaskGroup[Unit],
  count~ : Int32,
  command : StringView,
  args : ArrayView[String],
  config~ : @plugin.HandshakeConfig = @plugin.handshake_config,
) -> WorkerPool {
  let n = if count <= 0 { 1 } else { count }
  let channels : Array[@rpcnet.Channel] = []
  let procs : Array[@process.Process] = []
  let addrs : Array[String] = []
  for _ in 0..<n {
    let p = PluginProcess::spawn(group, command, args, config~)
    channels.push(p.channel)
    procs.push(p.proc)
    addrs.push(p.handshake.addr)
  }
  let selector = @plugin.WorkerSelector::new(addrs)
  { channels, procs, selector, }
}

///|
pub fn WorkerPool::len(self : WorkerPool) -> Int32 {
  self.channels.length()
}

///|
pub async fn WorkerPool::unary(
  self : WorkerPool,
  path : String,
  request : Bytes,
  timeout_millis? : Int32,
) -> @client.CallReply {
  let (idx, _) = self.selector.next()
  self.channels[idx].unary(path, request, timeout_millis?)
}

///|
pub fn WorkerPool::close(self : WorkerPool) -> Unit {
  for ch in self.channels {
    ch.close()
  }
  for p in self.procs {
    p.cancel()
  }
}
