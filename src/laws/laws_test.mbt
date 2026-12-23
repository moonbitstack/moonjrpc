///|
test "moonjrpc formal laws" {
  assert_eq(@laws.clamp_batch_limit(0), 1)
  assert_eq(@laws.clamp_batch_limit(4096), 1024)
  assert_eq(@laws.clamp_batch_limit(16), 16)
  assert_eq(@laws.remaining_frame_budget(64, 256), 192)
  assert_true(@laws.valid_version_tag(2, 0))
}
