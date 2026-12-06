///|
async test "worker pool distributes unary calls across multiple grpc servers" {
  @async.with_task_group(group => {
    let s1 = @rpcnet.GrpcServer::new()
    s1.register_unary("/echo.Echo/Say", (_ctx, req) => b"w1:" + req)
    let p1 = s1.bind(port=0).port()
    let t1 = group.spawn(() => s1.serve())

    let s2 = @rpcnet.GrpcServer::new()
    s2.register_unary("/echo.Echo/Say", (_ctx, req) => b"w2:" + req)
    let p2 = s2.bind(port=0).port()
    let t2 = group.spawn(() => s2.serve())

    @async.sleep(100)
    let pool = @host.WorkerPool::connect([
      "127.0.0.1:" + p1.to_string(),
      "127.0.0.1:" + p2.to_string(),
    ])
    let r1 = pool.unary("/echo.Echo/Say", b"a")
    let r2 = pool.unary("/echo.Echo/Say", b"b")
    let r3 = pool.unary("/echo.Echo/Say", b"c")
    assert_eq(r1.messages[0], b"w1:a")
    assert_eq(r2.messages[0], b"w2:b")
    assert_eq(r3.messages[0], b"w1:c")
    pool.close()
    t1.cancel()
    t2.cancel()
  })
}
