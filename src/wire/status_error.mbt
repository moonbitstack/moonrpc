///|
/// The error a handler raises to answer with a status of its choosing:
/// grpc-go's `status.Error`. A typed handler turns it into the call's
/// `grpc-status` and `grpc-message`.
pub(all) suberror StatusError {
  StatusError(Status, String)
}

///|
pub impl Show for StatusError with fn output(self, logger) {
  let StatusError(status, message) = self
  logger.write_string(status.name() + ": " + message)
}

///|
pub extend StatusError with Show::{to_string, output}

///|
/// Classify a gRPC status into `moonward.ErrorClass` (`Refused < Exceeded < Broken`).
pub fn Status::error_class(self : Status) -> @moonward.ErrorClass {
  match self {
    ResourceExhausted => @moonward.ErrorClass::Exceeded
    Unavailable | DeadlineExceeded | Aborted | Internal | DataLoss | Unknown =>
      @moonward.ErrorClass::Broken
    Ok
    | Cancelled
    | InvalidArgument
    | NotFound
    | AlreadyExists
    | PermissionDenied
    | FailedPrecondition
    | OutOfRange
    | Unimplemented
    | Unauthenticated => @moonward.ErrorClass::Refused
  }
}

///|
/// Return the `moonward.ErrorClass` for this `StatusError`.
pub fn StatusError::error_class(self : StatusError) -> @moonward.ErrorClass {
  let StatusError(status, _) = self
  status.error_class()
}

///|
pub impl @moonward.ErrorClassified for StatusError with fn error_class(self) {
  StatusError::error_class(self)
}
