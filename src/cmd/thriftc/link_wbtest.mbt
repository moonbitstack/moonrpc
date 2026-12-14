// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "thriftc link path helpers delegate to moonglob" {
  assert_eq(dir_of("shared.thrift"), "")
  assert_eq(dir_of("sub/shared.thrift"), "sub")
  assert_eq(dir_of("sub\\nested\\shared.thrift"), "sub/nested")

  assert_eq(basename("shared.thrift"), "shared.thrift")
  assert_eq(basename("sub/shared.thrift"), "shared.thrift")
  assert_eq(basename("sub\\shared.thrift"), "shared.thrift")

  assert_eq(include_prefix("sub/shared.thrift"), "shared")
  assert_eq(include_prefix("sub\\shared.thrift"), "shared")
  assert_eq(include_prefix("sub/custom.idl"), "custom.idl")

  assert_eq(join("", "shared.thrift"), "shared.thrift")
  assert_eq(join("idl", "sub/shared.thrift"), "idl/sub/shared.thrift")
  assert_eq(join("idl\\v1", "shared.thrift"), "idl/v1/shared.thrift")
  assert_eq(join("idl", "/abs/shared.thrift"), "/abs/shared.thrift")
  assert_eq(join("idl", "C:\\abs\\shared.thrift"), "C:\\abs\\shared.thrift")
}
