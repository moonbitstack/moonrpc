// Channelz recent error event ring buffer and TLS handshake summary records.

///|
/// A single error event recorded in a Channelz ring buffer.
#derive(Eq, Debug)
pub(all) struct ErrorEvent {
  timestamp_ms : Int64
  status_code : Int32
  message : String
  target : String
}

///|
/// Fixed-capacity ring buffer keeping the most recent `capacity` error events.
pub struct ErrorRing {
  capacity : Int32
  events : Array[ErrorEvent]
  mut total : Int64
}

///|
/// Create a new `ErrorRing` with the given maximum retained event count.
pub fn ErrorRing::new(capacity~ : Int32 = 32) -> ErrorRing {
  let cap = if capacity < 1 { 1 } else { capacity }
  { capacity: cap, events: [], total: 0L, }
}

///|
/// Record an error event, evicting the oldest when at capacity.
pub fn ErrorRing::record(
  self : ErrorRing,
  timestamp_ms : Int64,
  status_code : Int32,
  message : String,
  target~ : String = "",
) -> Unit {
  self.total = self.total + 1L
  if self.events.length() >= self.capacity {
    ignore(self.events.remove(0))
  }
  self.events.push({ timestamp_ms, status_code, message, target, })
}

///|
/// Snapshot of retained error events, oldest first.
pub fn ErrorRing::snapshot(self : ErrorRing) -> Array[ErrorEvent] {
  self.events.copy()
}

///|
/// Total number of errors recorded since creation (including evicted ones).
pub fn ErrorRing::total_count(self : ErrorRing) -> Int64 {
  self.total
}

///|
/// Number of currently retained events in the ring buffer.
pub fn ErrorRing::len(self : ErrorRing) -> Int32 {
  self.events.length()
}

///|
/// Summary of a socket's TLS handshake parameters for Channelz inspection.
#derive(Eq, Debug)
pub(all) struct TlsSummary {
  protocol_version : String
  cipher_suite : String
  alpn : String
  peer_subject : String
  verified : Bool
}

///|
pub fn TlsSummary::new(
  protocol_version~ : String = "TLSv1.3",
  cipher_suite~ : String = "",
  alpn~ : String = "h2",
  peer_subject~ : String = "",
  verified~ : Bool = true,
) -> TlsSummary {
  { protocol_version, cipher_suite, alpn, peer_subject, verified, }
}
