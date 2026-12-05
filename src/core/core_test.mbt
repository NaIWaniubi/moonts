test "labels are canonical and reject duplicates" {
  let labels = @core.Labels::new([("zone", "b"), ("host", "a")])
  assert_eq(labels.names, ["host", "zone"])
  assert_eq(labels.values, ["a", "b"])
  assert_eq(labels.get("host"), Some("a"))
  assert_eq(labels.get("missing"), None)
  let _ = @core.Labels::new([("host", "a"), ("host", "b")]) catch { error =>
    {
      assert_true(error is @core.CoreError::DuplicateLabel("host"))
      return ()
    }
  }
  fail("duplicate label accepted")
}

test "invalid label names are rejected" {
  let _ = @core.Labels::new([("bad-name", "x")]) catch { error =>
    {
      assert_true(error is @core.CoreError::InvalidLabel("bad-name"))
      return ()
    }
  }
  fail("invalid label accepted")
}

test "empty metric names are rejected" {
  let labels = @core.Labels::new([])
  let _ = @core.SeriesKey::new("", labels) catch { error =>
    {
      assert_true(error is @core.CoreError::EmptyMetric)
      return ()
    }
  }
  fail("empty metric accepted")
}

test "append selects by metric and labels" {
  let db = @core.Database::default()
  let a = @core.Labels::new([("host", "a")])
  let b = @core.Labels::new([("host", "b")])
  db.append("cpu", a, 0L, 1.0)
  db.append("cpu", b, 0L, 10.0)
  db.append("cpu", a, 1000L, 2.0)
  let selected = db.select("cpu", [("host", "a")], 0L, 2000L)
  assert_eq(selected.length(), 1)
  assert_eq(selected[0].chunks[0].samples.length(), 2)
  assert_eq(selected[0].chunks[0].samples[1].value, 2.0)
  assert_eq(db.select("mem", [], 0L, 2000L).length(), 0)
}

test "out of order writes are rejected" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([])
  db.append("cpu", labels, 1000L, 1.0)
  db.append("cpu", labels, 999L, 2.0) catch { error =>
    {
      assert_true(error is @core.CoreError::OutOfOrder(999L, 1000L))
      return ()
    }
  }
  fail("out-of-order write accepted")
  assert_eq(db.stats().sample_count, 1)
}

test "non finite writes are rejected" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([])
  db.append("cpu", labels, 2000L, 0.0 / 0.0) catch { error =>
    {
      assert_true(error is @core.CoreError::NonFiniteValue)
      return ()
    }
  }
  fail("non-finite write accepted")
  assert_eq(db.stats().sample_count, 0)
}

test "chunk splitting respects sample limit" {
  let db = @core.Database::new({ chunk_span_ms: 10000L, max_samples_per_chunk: 2, retention_ms: 0L })
  let labels = @core.Labels::new([])
  for i in 0..<5 {
    db.append("cpu", labels, i.to_int64() * 1000L, i.to_double())
  }
  let selected = db.select("cpu", [], 0L, 10000L)
  assert_eq(selected[0].chunks.length(), 3)
  assert_eq(db.stats().chunk_count, 3)
}

test "range query carries the latest sample forward" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([])
  db.append("cpu", labels, 0L, 1.0)
  db.append("cpu", labels, 1000L, 2.0)
  let result = db.query_range("cpu", [], 0L, 3000L, 1000L)
  assert_eq(result.length(), 1)
  assert_eq(result[0].chunks[0].samples.length(), 4)
  assert_eq(result[0].chunks[0].samples[3].value, 2.0)
}

test "downsample uses an overflow safe mean" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([])
  db.append("cpu", labels, 0L, 1.7976931348623157e308)
  db.append("cpu", labels, 1000L, 1.7976931348623157e308)
  assert_eq(db.downsample("cpu", 10000L), 1)
  let selected = db.select("cpu", [], 0L, 10000L)
  assert_eq(selected[0].chunks[0].samples[0].value, 1.7976931348623157e308)
}

test "retention underflow keeps every representable sample" {
  let db = @core.Database::new({ chunk_span_ms: 10000L, max_samples_per_chunk: 120, retention_ms: 1L })
  let labels = @core.Labels::new([])
  db.append("cpu", labels, -9_223_372_036_854_775_808L, 1.0)
  assert_eq(db.apply_retention(-9_223_372_036_854_775_808L), 0)
  assert_eq(db.stats().sample_count, 1)
}

test "downsample clamps underflowing bucket starts to Int64 MIN" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([])
  db.append("cpu", labels, -9_223_372_036_854_775_808L, 1.0)
  assert_eq(db.downsample("cpu", 10L), 1)
  let selected = db.select("cpu", [], -9_223_372_036_854_775_808L, -9_223_372_036_854_775_808L)
  assert_eq(selected[0].chunks[0].samples[0].timestamp_ms, -9_223_372_036_854_775_808L)
}

test "range query terminates safely at the Int64 boundary" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([])
  let max = 9_223_372_036_854_775_807L
  db.append("cpu", labels, max - 10L, 1.0)
  let result = db.query_range("cpu", [], max - 10L, max, 3L)
  assert_eq(result.length(), 1)
  assert_eq(result[0].chunks[0].samples.length(), 4)
  assert_eq(result[0].chunks[0].samples[3].timestamp_ms, max - 1L)
}

test "retention and downsample update stored samples" {
  let db = @core.Database::new({ chunk_span_ms: 10000L, max_samples_per_chunk: 120, retention_ms: 2000L })
  let labels = @core.Labels::new([])
  db.append("cpu", labels, 0L, 1.0)
  db.append("cpu", labels, 1000L, 3.0)
  db.append("cpu", labels, 3000L, 5.0)
  assert_eq(db.apply_retention(3000L), 1)
  assert_eq(db.stats().sample_count, 2)
  assert_eq(db.downsample("cpu", 1000L), 2)
  assert_eq(db.stats().sample_count, 2)
}
