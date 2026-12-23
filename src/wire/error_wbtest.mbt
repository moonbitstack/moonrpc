///|
test "Status::error_class classifies gRPC codes into Refused, Exceeded, and Broken" {
  assert_eq(
    Status::ResourceExhausted.error_class(),
    @moonward.ErrorClass::Exceeded,
  )
  assert_eq(Status::Unavailable.error_class(), @moonward.ErrorClass::Broken)
  assert_eq(
    Status::DeadlineExceeded.error_class(),
    @moonward.ErrorClass::Broken,
  )
  assert_eq(Status::Aborted.error_class(), @moonward.ErrorClass::Broken)
  assert_eq(Status::Internal.error_class(), @moonward.ErrorClass::Broken)
  assert_eq(Status::DataLoss.error_class(), @moonward.ErrorClass::Broken)
  assert_eq(Status::Unknown.error_class(), @moonward.ErrorClass::Broken)
  assert_eq(
    Status::InvalidArgument.error_class(),
    @moonward.ErrorClass::Refused,
  )
  assert_eq(Status::NotFound.error_class(), @moonward.ErrorClass::Refused)
  assert_eq(
    Status::PermissionDenied.error_class(),
    @moonward.ErrorClass::Refused,
  )
  assert_eq(
    Status::Unauthenticated.error_class(),
    @moonward.ErrorClass::Refused,
  )
}

///|
test "StatusError implements @moonward.ErrorClassified" {
  let err : StatusError = StatusError(Status::Unavailable, "try later")
  let cls : @moonward.ErrorClass = @moonward.ErrorClassified::error_class(err)
  assert_eq(cls, @moonward.ErrorClass::Broken)
  let quota : StatusError = StatusError(Status::ResourceExhausted, "slow down")
  assert_eq(quota.error_class(), @moonward.ErrorClass::Exceeded)
  let bad : StatusError = StatusError(Status::InvalidArgument, "bad input")
  assert_eq(bad.error_class(), @moonward.ErrorClass::Refused)
}
