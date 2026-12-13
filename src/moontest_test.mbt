///|
test "RpcContext resolves @moondi.Key[T] with moontest TestCtx" {
  let k_cfg : @moondi.Key[String] = @moondi.key("grpc-endpoint")
  let m = @moondi.di_module().provide(k_cfg, _s => "127.0.0.1:50051")
  let c = @moondi.Container::of([m])
  let tctx = @moontest.TestCtx::new(name="moonrpc-di", container=c)
  let rctx = @moonrpc.RpcContext::empty().with_scope(tctx.di_scope().unwrap())
  let endpoint = rctx.resolve(k_cfg)
  @moontest.expect(endpoint).to_eq("127.0.0.1:50051")
  tctx.close()
}
