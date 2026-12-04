test "directory sync accepts an existing directory" {
  assert_eq(@native.sync_directory("."), 0)
}

test "directory sync rejects a missing directory" {
  assert_true(@native.sync_directory("__moonts_missing_directory__") != 0)
}
