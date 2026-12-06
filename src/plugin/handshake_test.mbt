///|
test "handshake round-trip without cert" {
  let hs : @plugin.Handshake = {
    core_version: 1,
    app_version: 1,
    network: "tcp",
    addr: "127.0.0.1:12000",
    protocol: Grpc,
    server_cert: None,
  }
  let line = hs.encode()
  assert_eq(line, "1|1|tcp|127.0.0.1:12000|grpc")
  let parsed = @plugin.Handshake::parse(line)
  assert_eq(parsed, hs)
  let (host, port) = @plugin.split_host_port(parsed.addr)
  assert_eq(host, "127.0.0.1")
  assert_eq(port, 12000)
}

///|
test "handshake round-trip with cert and trailing newline" {
  let line = "1|1|tcp|127.0.0.1:50051|grpc|MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A\r\n"
  let parsed = @plugin.Handshake::parse(line)
  assert_eq(parsed.protocol, Grpc)
  assert_eq(parsed.server_cert, Some("MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A"))
}

///|
test "handshake rejects bad core version and malformed input" {
  let bad_ver = Ok(@plugin.Handshake::parse("2|1|tcp|127.0.0.1:12000|grpc")) catch {
    e => Err(e)
  }
  assert_eq(bad_ver, Err(UnsupportedCoreVersion(2)))
  let bad_fmt = Ok(@plugin.Handshake::parse("1|1|tcp|127.0.0.1:12000")) catch {
    e => Err(e)
  }
  assert_eq(bad_fmt is Err(InvalidHandshake(_)), true)
}

///|
test "worker selector distributes round-robin and skips unhealthy workers" {
  let sel = @plugin.WorkerSelector::new([
    "127.0.0.1:12001", "127.0.0.1:12002", "127.0.0.1:12003",
  ])
  assert_eq(sel.next(), (0, "127.0.0.1:12001"))
  assert_eq(sel.next(), (1, "127.0.0.1:12002"))
  sel.set_healthy(2, false)
  assert_eq(sel.next(), (0, "127.0.0.1:12001"))
  assert_eq(sel.next(), (1, "127.0.0.1:12002"))
  sel.set_healthy(0, false)
  sel.set_healthy(1, false)
  let none_ok = Ok(sel.next()) catch { e => Err(e) }
  assert_eq(none_ok, Err(NoHealthyWorker))
}
