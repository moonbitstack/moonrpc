// The client half of Apache Thrift's cross test: the calls
// `test/go/src/bin/testclient/main.go` makes, in the same order and against the same
// expected answers, so pointing this at a reference server checks what that client checks.
//
// A mismatch stops the run: the sequence is one conversation, and a wrong answer early
// makes the rest of it meaningless.

///|
/// A scalar or a list standing where the reference client compares one: the message names
/// the call, since the caller has no stack trace to read.
fn[T : Eq + Debug] expect(what : String, want : T, got : T) -> Unit {
  if want != got {
    abort(
      "\{what}: want \{@debug.Debug::to_repr(want)}, got \{@debug.Debug::to_repr(got)}",
    )
  }
}

///|
/// The same for the structs here, which have no `Show` to print themselves with.
fn expect_struct(what : String, same : Bool) -> Unit {
  if !same {
    abort("\{what}: the answer differs from the request")
  }
}
