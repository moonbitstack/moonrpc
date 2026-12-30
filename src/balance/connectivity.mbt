// The gRPC sub-connection connectivity state machine (← gRPC `connectivity.State`): each address the
// Channel dials is a `SubConn` that moves through IDLE → CONNECTING → READY, drops to
// TRANSIENT_FAILURE on error (then retries via CONNECTING after backoff), and ends at SHUTDOWN. The
// load balancer picks among the sub-connections that are READY; the connection pool holds them. This
// is the pure state core — the Channel calls the transition methods as real socket events happen.

///|
/// A sub-connection's connectivity state (← gRPC `connectivity.State`).
#derive(Eq, Debug)
pub(all) enum ConnectivityState {
  Idle
  Connecting
  Ready
  TransientFailure
  Shutdown
}

///|
/// One address the Channel dials, tracking its connectivity state.
pub struct SubConn {
  address : String
  mut state : ConnectivityState
}

///|
/// A fresh sub-connection to `address`, starting IDLE.
pub fn SubConn::new(address : String) -> SubConn {
  { address, state: Idle, }
}

///|
/// Begin connecting (IDLE or TRANSIENT_FAILURE → CONNECTING). A no-op once SHUTDOWN or already
/// connecting/ready.
pub fn SubConn::connect(self : SubConn) -> Unit {
  match self.state {
    Idle | TransientFailure => self.state = Connecting
    _ => ()
  }
}

///|
/// The connection attempt succeeded (CONNECTING → READY).
pub fn SubConn::on_connected(self : SubConn) -> Unit {
  if self.state is Connecting {
    self.state = Ready
  }
}

///|
/// A connection attempt or an established connection failed (→ TRANSIENT_FAILURE), unless shut down.
pub fn SubConn::on_failure(self : SubConn) -> Unit {
  if self.state != Shutdown {
    self.state = TransientFailure
  }
}

///|
/// A READY connection went idle (READY → IDLE).
pub fn SubConn::on_idle(self : SubConn) -> Unit {
  if self.state is Ready {
    self.state = Idle
  }
}

///|
/// Shut the sub-connection down permanently (→ SHUTDOWN, a terminal state).
pub fn SubConn::shutdown(self : SubConn) -> Unit {
  self.state = Shutdown
}

///|
/// Whether this sub-connection can carry RPCs right now.
pub fn SubConn::is_ready(self : SubConn) -> Bool {
  self.state is Ready
}

///|
pub extend ConnectivityState with Debug::{to_repr}

///|
pub extend ConnectivityState with Eq::{not_equal, equal}

///|
/// The connection-backoff schedule gRPC specifies: one second, times 1.6 each time,
/// capped at two minutes, with the wait drawn from ±20% of it.
pub let backoff : @moonward.Backoff = {
  ..@moonward.backoff,
  base: @moondate.Span::new(millis=1000L),
  cap: @moondate.Span::new(millis=120_000L),
  factor: 1.6,
  jitter: @moonward.Spread(0.2),
}

///|
/// The shortest time a connection attempt may be given before it counts as failed,
/// however short the backoff has become (`minConnectTimeout`).
pub let min_connect_timeout : @moondate.Span = @moondate.Span::new(
  millis=20_000L,
)

///|
/// One backend's reconnect clock: how many dials have failed in a row, and when the
/// next one may happen.
pub(all) struct Reconnect {
  backoff : @moonward.Backoff
  mut failures : Int32
  mut next_at : Int64
}

///|
/// A reconnect clock that dials at once.
pub fn Reconnect::new(
  backoff~ : @moonward.Backoff = backoff,
  now~ : Int64 = 0L,
) -> Reconnect {
  { backoff, failures: 0, next_at: now, }
}

///|
/// Record a failed dial at `now` and schedule the next one. `roll` draws the jitter.
pub fn Reconnect::failed(
  self : Reconnect,
  now : Int64,
  roll~ : Double = 0.5,
) -> Unit {
  self.failures = self.failures + 1
  let wait = self.backoff.delay(self.failures, random=roll)
  self.next_at = now + wait.nanos / 1_000_000L
}

///|
/// Record a dial that worked: the next failure starts the schedule over.
pub fn Reconnect::succeeded(self : Reconnect) -> Unit {
  self.failures = 0
  self.next_at = 0L
}

///|
/// Whether a dial may be made now, or how long is left before it may (`0` when it may).
pub fn Reconnect::wait_millis(self : Reconnect, now : Int64) -> Int64 {
  let left = self.next_at - now
  if left < 0L {
    0L
  } else {
    left
  }
}

///|
/// Whether a dial may be made now.
pub fn Reconnect::due(self : Reconnect, now : Int64) -> Bool {
  self.wait_millis(now) == 0L
}
