///|
test "cancel token cascades to children and fires hooks once" {
  let root = CancelToken::new()
  let child = root.child()
  let grandchild = child.child()
  let mut hook_hits = 0
  let mut seen : String? = None
  grandchild.on_cancel(fn(r) {
    hook_hits = hook_hits + 1
    seen = r
  })
  assert_eq(root.is_cancelled(), false)
  assert_eq(grandchild.is_cancelled(), false)
  root.cancel(reason=Some("RST_STREAM"))
  // Second cancel is idempotent.
  root.cancel(reason=Some("ignored"))
  assert_eq(root.is_cancelled(), true)
  assert_eq(child.is_cancelled(), true)
  assert_eq(grandchild.is_cancelled(), true)
  assert_eq(hook_hits, 1)
  assert_eq(seen, Some("RST_STREAM"))
  // Child derived after cancel starts pre-cancelled.
  assert_eq(root.child().is_cancelled(), true)
}
