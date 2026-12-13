///|
test "percent_decode unescapes Connect GET query values" {
  assert_eq(percent_decode("hello%20world%21"), "hello world!")
  assert_eq(percent_decode("%E4%B8%AD%E6%96%87"), "中文")
}
