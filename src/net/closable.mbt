// @moonsync.AsyncClosable implementations for native moonrpc channels so
// `moonsync.Scope::manage_async` and `with_resource_async` cleanly tear down
// sockets without Windows IOCP cancellation hangs.

///|
pub impl @moonsync.AsyncClosable for Channel with fn close_async(self) {
  self.close()
}

///|
pub impl @moonsync.AsyncClosable for MuxChannel with fn close_async(self) {
  self.close()
}

///|
pub impl @moonsync.AsyncClosable for ManagedChannel with fn close_async(self) {
  self.close()
}
