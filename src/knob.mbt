// @moonknob-governed configuration record for moonrpc.
// Precedence: Preset < RpcConfig < Flat.

///|
/// Unified RPC transport & governance settings governed by `@moonknob`.
#derive(Eq, Debug)
pub(all) struct RpcConfig {
  max_recv_message_size : Int32
  max_send_message_size : Int32
  max_concurrent_streams : Int32
  initial_window_size : Int32
  keepalive_time_ms : Int64
  keepalive_timeout_ms : Int64
  compression_threshold : Int32
  retry_budget_ratio : Double
}

///|
/// Default preset matching gRPC / HTTP/2 defaults.
pub let default_rpc_config : RpcConfig = {
  max_recv_message_size: @wire.max_message_size,
  max_send_message_size: @wire.max_message_size,
  max_concurrent_streams: @server.default_max_streams,
  initial_window_size: @wire.default_window_size,
  keepalive_time_ms: 0L,
  keepalive_timeout_ms: 20_000L,
  compression_threshold: 1024,
  retry_budget_ratio: 0.1,
}

///|
/// Resolve effective `RpcConfig` using `@moonknob.Merge` precedence:
/// `Preset < config (Record) < flat parameters`.
#callsite(autofill(loc))
pub fn RpcConfig::resolve(
  config? : RpcConfig,
  max_recv_message_size? : Int32,
  max_send_message_size? : Int32,
  max_concurrent_streams? : Int32,
  initial_window_size? : Int32,
  keepalive_time_ms? : Int64,
  keepalive_timeout_ms? : Int64,
  compression_threshold? : Int32,
  retry_budget_ratio? : Double,
  wins~ : @moonknob.Wins = @moonknob.Wins::Extra,
  clash~ : @moonknob.OnClash[RpcConfig] = @moonknob.OnClash::Ignore,
  loc~ : SourceLoc,
) -> (RpcConfig, @moonknob.Provenance) {
  let base = config.unwrap_or(default_rpc_config)
  let prov = @moonknob.Provenance::new()
  let merge = @moonknob.Merge::new(wins)
  let rec_origin = @moonknob.Origin::Record("RpcConfig")
  let merged : RpcConfig = {
    max_recv_message_size: merge.pick_traced(
      prov,
      "max_recv_message_size",
      base.max_recv_message_size,
      rec_origin,
      max_recv_message_size,
      @moonknob.Origin::here_flat("max_recv_message_size", loc~),
    ),
    max_send_message_size: merge.pick_traced(
      prov,
      "max_send_message_size",
      base.max_send_message_size,
      rec_origin,
      max_send_message_size,
      @moonknob.Origin::here_flat("max_send_message_size", loc~),
    ),
    max_concurrent_streams: merge.pick_traced(
      prov,
      "max_concurrent_streams",
      base.max_concurrent_streams,
      rec_origin,
      max_concurrent_streams,
      @moonknob.Origin::here_flat("max_concurrent_streams", loc~),
    ),
    initial_window_size: merge.pick_traced(
      prov,
      "initial_window_size",
      base.initial_window_size,
      rec_origin,
      initial_window_size,
      @moonknob.Origin::here_flat("initial_window_size", loc~),
    ),
    keepalive_time_ms: merge.pick_traced(
      prov,
      "keepalive_time_ms",
      base.keepalive_time_ms,
      rec_origin,
      keepalive_time_ms,
      @moonknob.Origin::here_flat("keepalive_time_ms", loc~),
    ),
    keepalive_timeout_ms: merge.pick_traced(
      prov,
      "keepalive_timeout_ms",
      base.keepalive_timeout_ms,
      rec_origin,
      keepalive_timeout_ms,
      @moonknob.Origin::here_flat("keepalive_timeout_ms", loc~),
    ),
    compression_threshold: merge.pick_traced(
      prov,
      "compression_threshold",
      base.compression_threshold,
      rec_origin,
      compression_threshold,
      @moonknob.Origin::here_flat("compression_threshold", loc~),
    ),
    retry_budget_ratio: merge.pick_traced(
      prov,
      "retry_budget_ratio",
      base.retry_budget_ratio,
      rec_origin,
      retry_budget_ratio,
      @moonknob.Origin::here_flat("retry_budget_ratio", loc~),
    ),
  }
  let settled = merge.settle(clash, base, merged, "RpcConfig::resolve", loc~)
  (settled, prov)
}
