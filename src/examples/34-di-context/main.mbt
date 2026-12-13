///|
fn main {
  let max_frame_key : @moondi.Key[Int32] = @moondi.key("rpc.max_frame")
  let max_streams_key : @moondi.Key[Int32] = @moondi.key("rpc.max_streams")
  let mod_ = @moondi.di_module()
    .provide(max_frame_key, _ => @moonrpc.default_max_frame_size)
    .provide(max_streams_key, _ => @moonrpc.default_max_streams)
  let container = @moondi.Container::of([mod_])
  container.run(scope => {
    let f = scope[max_frame_key]
    let s = scope[max_streams_key]
    println("moonrpc 34-di-context: frame=\{f} streams=\{s}")
  })
}
