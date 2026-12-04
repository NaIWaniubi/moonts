test "mutated chunks snapshots and wal frames never panic" {
  let samples : Array[@core.Sample] = [
    { timestamp_ms: 0L, value: 1.0 },
    { timestamp_ms: 1000L, value: 2.0 },
    { timestamp_ms: 2500L, value: -3.5 },
  ]
  let chunk = @codec.encode_chunk({ start_ms: 0L, samples })
  let db = @core.Database::default()
  let labels = @core.Labels::new([("host", "fuzz")])
  db.append("cpu", labels, 0L, 1.0)
  let snapshot = @codec.encode_database(db)
  let entry : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: 0L, value: 1.0 }
  let wal = @codec.encode_wal_frame(entry)
  let mut state = 0x12345678
  let mut handled = 0
  for _ in 0..<1000 {
    state = state * 1103515245 + 12345
    let bytes = chunk.to_array()
    let index = (state & 0x7FFFFFFF) % bytes.length()
    bytes[index] = (bytes[index].to_int() ^ 0x5A).to_byte()
    let _ = @codec.decode_chunk(Bytes::from_array(bytes[:])) catch { _ => { start_ms: 0L, samples: [] } }
    handled += 1

    state = state * 1103515245 + 12345
    let bytes = snapshot.to_array()
    let index = (state & 0x7FFFFFFF) % bytes.length()
    bytes[index] = (bytes[index].to_int() ^ 0xA5).to_byte()
    let _ = @codec.decode_database(Bytes::from_array(bytes[:])) catch { _ => @core.Database::default() }
    handled += 1

    state = state * 1103515245 + 12345
    let bytes = wal.to_array()
    let index = (state & 0x7FFFFFFF) % bytes.length()
    bytes[index] = (bytes[index].to_int() ^ 0x3C).to_byte()
    let _ = @codec.recover_wal(Bytes::from_array(bytes[:]))
    handled += 1
  }
  assert_eq(handled, 3000)
}

test "all truncated prefixes are rejected or recovered without panic" {
  let samples : Array[@core.Sample] = [
    { timestamp_ms: 0L, value: 1.0 },
    { timestamp_ms: 1000L, value: 2.0 },
  ]
  let chunk = @codec.encode_chunk({ start_ms: 0L, samples })
  for length in 0..<chunk.length() {
    let prefix = chunk.get_view(start=0, end=length).unwrap().to_owned()
    let _ = @codec.decode_chunk(prefix) catch { _ => { start_ms: 0L, samples: [] } }
  }
  assert_true(true)
}
