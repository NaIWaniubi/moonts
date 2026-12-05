test "crc32 matches the standard check vector" {
  assert_eq(@codec.crc32(b""), 0U)
  assert_eq(@codec.crc32(b"123456789"), 0xCBF43926U)
}

test "varint roundtrips signed bit patterns" {
  let values = [0, 1, 127, 128, 255, 256, 16383, 16384, 1000000, -1, -2147483648]
  let buf : Array[Byte] = []
  for value in values {
    @codec.write_varint(buf, value)
  }
  let reader = @codec.Reader::new(Bytes::from_array(buf[:]))
  for value in values {
    assert_eq(reader.read_varint(), value)
  }
  assert_eq(reader.remaining(), 0)
}

test "varint rejects truncated and overflowing input" {
  let truncated = @codec.Reader::new(b"\x80")
  assert_true((truncated.read_varint() catch { _ => -999 }) == -999)
  let overflow = @codec.Reader::new(b"\x80\x80\x80\x80\x10")
  assert_true((overflow.read_varint() catch { _ => -999 }) == -999)
}

test "varint64 rejects a tenth byte with excess bits" {
  let data : Array[Byte] = [0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x03]
  let reader = @codec.Reader::new(Bytes::from_array(data[:]))
  assert_true((reader.read_varint64() catch { _ => 0UL }) == 0UL)
}

test "chunk decoder rejects non finite values with a valid checksum" {
  let buf : Array[Byte] = []
  for byte in @utf8.encode("MTS1").iter() {
    buf.push(byte)
  }
  @codec.write_u8(buf, 1)
  @codec.write_u8(buf, 1)
  @codec.write_u32_le(buf, 1U)
  @codec.write_i64_le(buf, 0L)
  @codec.write_f64_le(buf, 0.0 / 0.0)
  let body = Bytes::from_array(buf[:])
  @codec.write_u32_le(buf, @codec.crc32(body))
  let rejected = @codec.decode_chunk(Bytes::from_array(buf[:])) catch { _ => { start_ms: 0L, samples: [] } }
  assert_eq(rejected.samples.length(), 0)
}

test "chunk decoder rejects decreasing timestamps with a valid checksum" {
  let buf : Array[Byte] = []
  for byte in @utf8.encode("MTS1").iter() {
    buf.push(byte)
  }
  @codec.write_u8(buf, 1)
  @codec.write_u8(buf, 1)
  @codec.write_u32_le(buf, 2U)
  @codec.write_i64_le(buf, 1000L)
  @codec.write_f64_le(buf, 1.0)
  @codec.write_zigzag64(buf, -1000L)
  @codec.write_u8(buf, 0)
  let body = Bytes::from_array(buf[:])
  @codec.write_u32_le(buf, @codec.crc32(body))
  let rejected = @codec.decode_chunk(Bytes::from_array(buf[:])) catch { _ => { start_ms: 0L, samples: [] } }
  assert_eq(rejected.samples.length(), 0)
}

test "chunk encoder rejects non finite values" {
  let samples : Array[@core.Sample] = [{ timestamp_ms: 0L, value: 0.0 / 0.0 }]
  let _ = @codec.encode_chunk({ start_ms: 0L, samples }) catch { _ => return () }
  fail("non-finite chunk accepted")
}

test "chunk encoder rejects decreasing timestamps" {
  let samples : Array[@core.Sample] = [{ timestamp_ms: 1000L, value: 1.0 }, { timestamp_ms: 999L, value: 2.0 }]
  let _ = @codec.encode_chunk({ start_ms: 1000L, samples }) catch { _ => return () }
  fail("decreasing chunk timestamps accepted")
}

test "strings preserve unicode and reject bad utf8" {
  let buf : Array[Byte] = []
  @codec.write_string(buf, "hello 世界 🚀")
  let reader = @codec.Reader::new(Bytes::from_array(buf[:]))
  assert_eq(reader.read_string(), "hello 世界 🚀")
  let bad = @codec.Reader::new(b"\x01\xff")
  assert_true((bad.read_string() catch { _ => "bad" }) == "bad")
}

test "chunk roundtrip preserves timestamps and float bits" {
  let samples : Array[@core.Sample] = [
    { timestamp_ms: -1000L, value: 1.5 },
    { timestamp_ms: -900L, value: 1.5 },
    { timestamp_ms: -700L, value: -2.25 },
    { timestamp_ms: 1000L, value: 3.141592653589793 },
  ]
  let encoded = @codec.encode_chunk({ start_ms: -1000L, samples })
  let decoded = @codec.decode_chunk(encoded)
  assert_eq(decoded.start_ms, -1000L)
  assert_eq(decoded.samples.length(), samples.length())
  for i in 0..<samples.length() {
    assert_eq(decoded.samples[i].timestamp_ms, samples[i].timestamp_ms)
    assert_eq(decoded.samples[i].value.reinterpret_as_uint64(), samples[i].value.reinterpret_as_uint64())
  }
}

test "chunk rejects a flipped payload byte" {
  let samples : Array[@core.Sample] = [{ timestamp_ms: 0L, value: 1.0 }, { timestamp_ms: 1000L, value: 2.0 }]
  let encoded = @codec.encode_chunk({ start_ms: 0L, samples }).to_array()
  encoded[20] = encoded[20] ^ 0xFF
  let rejected = @codec.decode_chunk(Bytes::from_array(encoded[:])) catch { _ => { start_ms: 0L, samples: [] } }
  assert_eq(rejected.samples.length(), 0)
}

test "database snapshot roundtrip preserves series and samples" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([("host", "a")])
  db.append("cpu", labels, 0L, 1.0)
  db.append("cpu", labels, 1000L, 2.0)
  let image = @codec.encode_database(db)
  let restored = @codec.decode_database(image)
  assert_eq(restored.stats().sample_count, 2)
  let selected = restored.select("cpu", [("host", "a")], 0L, 2000L)
  assert_eq(selected.length(), 1)
  assert_eq(selected[0].chunks[0].samples[1].value, 2.0)
}

test "database snapshot rejects bad magic" {
  let rejected = @codec.decode_database(b"NOTADB!") catch { _ =>
    return ()
  }
  let _ = rejected
  fail("bad snapshot magic accepted")
}

test "snapshot checkpoint skips WAL prefix already included before crash" {
  let labels = @core.Labels::new([("host", "a")]) catch { _ => abort("labels") }
  let first : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 0L, value: 1.0 }
  let second : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 1000L, value: 2.0 }
  let db = @core.Database::default()
  db.append(first.metric, first.labels, first.timestamp_ms, first.value)
  db.append(second.metric, second.labels, second.timestamp_ms, second.value)
  let wal_buffer : Array[Byte] = []
  wal_buffer.append(@codec.encode_wal_frame(first).to_array())
  wal_buffer.append(@codec.encode_wal_frame(second).to_array())
  let wal = Bytes::from_array(wal_buffer[:])
  let checkpoint = @codec.wal_checkpoint(wal, wal.length().to_uint64())
  let snapshot = @codec.encode_database_with_checkpoint(db, Some(checkpoint))
  let decoded = @codec.decode_database_with_checkpoint(snapshot)
  assert_eq(decoded.database.stats().sample_count, 2)
  assert_true(decoded.wal_checkpoint is Some(_))
  let recovery = @codec.recover_wal_from_checkpoint(wal, decoded.wal_checkpoint)
  assert_eq(recovery.entries.length(), 0)
  assert_eq(recovery.consumed_bytes, wal.length())
  assert_eq(recovery.stopped_reason, None)
  assert_eq(recovery.checkpoint_error, false)
}

test "snapshot checkpoint replays only frames appended after the checkpoint" {
  let labels = @core.Labels::new([("host", "a")]) catch { _ => abort("labels") }
  let first : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 0L, value: 1.0 }
  let second : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 1000L, value: 2.0 }
  let db = @core.Database::default()
  db.append(first.metric, first.labels, first.timestamp_ms, first.value)
  let first_frame = @codec.encode_wal_frame(first)
  let wal_buffer : Array[Byte] = first_frame.to_array()
  wal_buffer.append(@codec.encode_wal_frame(second).to_array())
  let wal = Bytes::from_array(wal_buffer[:])
  let checkpoint = @codec.wal_checkpoint(wal, first_frame.length().to_uint64())
  let snapshot = @codec.encode_database_with_checkpoint(db, Some(checkpoint))
  let decoded = @codec.decode_database_with_checkpoint(snapshot)
  let recovery = @codec.recover_wal_from_checkpoint(wal, decoded.wal_checkpoint)
  assert_eq(recovery.entries.length(), 1)
  assert_eq(recovery.entries[0].timestamp_ms, 1000L)
  assert_eq(recovery.consumed_bytes, wal.length())
  assert_eq(recovery.stopped_reason, None)
  assert_eq(recovery.checkpoint_error, false)
  for entry in recovery.entries {
    decoded.database.append(entry.metric, entry.labels, entry.timestamp_ms, entry.value)
  }
  assert_eq(decoded.database.stats().sample_count, 2)
}

test "legacy snapshot without checkpoint still replays the complete WAL" {
  let labels = @core.Labels::new([("host", "a")]) catch { _ => abort("labels") }
  let first : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 0L, value: 1.0 }
  let second : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 1000L, value: 2.0 }
  let db = @core.Database::default()
  db.append(first.metric, first.labels, first.timestamp_ms, first.value)
  let wal_buffer : Array[Byte] = []
  wal_buffer.append(@codec.encode_wal_frame(first).to_array())
  wal_buffer.append(@codec.encode_wal_frame(second).to_array())
  let wal = Bytes::from_array(wal_buffer[:])
  let snapshot = @codec.encode_database(db)
  let decoded = @codec.decode_database_with_checkpoint(snapshot)
  assert_eq(decoded.wal_checkpoint, None)
  assert_eq(@codec.decode_database(snapshot).stats().sample_count, 1)
  let recovery = @codec.recover_wal_from_checkpoint(wal, decoded.wal_checkpoint)
  assert_eq(recovery.entries.length(), 2)
  assert_eq(recovery.stopped_reason, None)
  assert_eq(recovery.checkpoint_error, false)
}

test "WAL checkpoint rejects a prefix hash mismatch without replay" {
  let labels = @core.Labels::new([("host", "a")]) catch { _ => abort("labels") }
  let first : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 0L, value: 1.0 }
  let changed : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 0L, value: 9.0 }
  let second : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 1000L, value: 2.0 }
  let first_frame = @codec.encode_wal_frame(first)
  let checkpoint = @codec.wal_checkpoint(first_frame, first_frame.length().to_uint64())
  let wal_buffer : Array[Byte] = []
  wal_buffer.append(@codec.encode_wal_frame(changed).to_array())
  wal_buffer.append(@codec.encode_wal_frame(second).to_array())
  let recovery = @codec.recover_wal_from_checkpoint(Bytes::from_array(wal_buffer[:]), Some(checkpoint))
  assert_eq(recovery.entries.length(), 0)
  assert_eq(recovery.consumed_bytes, 0)
  assert_eq(recovery.stopped_reason, Some("WAL checkpoint prefix hash mismatch"))
  assert_eq(recovery.checkpoint_error, true)
}

test "WAL checkpoint rejects an offset beyond a non-empty WAL" {
  let labels = @core.Labels::new([("host", "a")]) catch { _ => abort("labels") }
  let first : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 0L, value: 1.0 }
  let second : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 1000L, value: 2.0 }
  let wal_buffer : Array[Byte] = []
  wal_buffer.append(@codec.encode_wal_frame(first).to_array())
  wal_buffer.append(@codec.encode_wal_frame(second).to_array())
  let wal = Bytes::from_array(wal_buffer[:])
  let checkpoint = @codec.wal_checkpoint(wal, wal.length().to_uint64())
  let first_only = @codec.encode_wal_frame(first)
  let recovery = @codec.recover_wal_from_checkpoint(first_only, Some(checkpoint))
  assert_eq(recovery.entries.length(), 0)
  assert_eq(recovery.stopped_reason, Some("WAL checkpoint offset exceeds WAL length"))
  assert_eq(recovery.checkpoint_error, true)
}

test "WAL checkpoint accepts an empty WAL after normal truncation" {
  let labels = @core.Labels::new([("host", "a")]) catch { _ => abort("labels") }
  let entry : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 0L, value: 1.0 }
  let frame = @codec.encode_wal_frame(entry)
  let checkpoint = @codec.wal_checkpoint(frame, frame.length().to_uint64())
  let recovery = @codec.recover_wal_from_checkpoint(b"", Some(checkpoint))
  assert_eq(recovery.entries.length(), 0)
  assert_eq(recovery.consumed_bytes, 0)
  assert_eq(recovery.stopped_reason, None)
  assert_eq(recovery.checkpoint_error, false)
}

test "zero checkpoint replays a new WAL after recover" {
  let labels = @core.Labels::new([("host", "a")]) catch { _ => abort("labels") }
  let entry : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 2000L, value: 3.0 }
  let checkpoint = @codec.wal_checkpoint(b"", 0UL)
  let recovery = @codec.recover_wal_from_checkpoint(@codec.encode_wal_frame(entry), Some(checkpoint))
  assert_eq(recovery.entries.length(), 1)
  assert_eq(recovery.entries[0].timestamp_ms, 2000L)
  assert_eq(recovery.stopped_reason, None)
  assert_eq(recovery.checkpoint_error, false)
}

test "wal recovery keeps the complete prefix before a torn tail" {
  let first : @codec.WalEntry = { metric: "cpu", labels: @core.Labels::new([("host", "a")]) catch { _ => abort("labels") }, timestamp_ms: 0L, value: 1.0 }
  let second : @codec.WalEntry = { metric: "cpu", labels: @core.Labels::new([("host", "b")]) catch { _ => abort("labels") }, timestamp_ms: 1000L, value: 2.0 }
  let data = @codec.encode_wal_frame(first).to_array()
  data.append(@codec.encode_wal_frame(second).to_array())
  data.push(0x01)
  let recovery = @codec.recover_wal(Bytes::from_array(data[:]))
  assert_eq(recovery.entries.length(), 2)
  assert_eq(recovery.entries[0].metric, "cpu")
  assert_true(recovery.stopped_reason is Some(_))
  assert_true(recovery.consumed_bytes < data.length())
}

test "wal recovery rejects maximum frame length without overflow or slicing" {
  let data : Array[Byte] = [0xFF, 0xFF, 0xFF, 0x7F]
  let recovery = @codec.recover_wal(Bytes::from_array(data[:]))
  assert_eq(recovery.entries.length(), 0)
  assert_eq(recovery.stopped_reason, Some("truncated frame payload"))
  assert_eq(recovery.consumed_bytes, 0)
}
