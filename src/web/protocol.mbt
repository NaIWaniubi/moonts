///|
/// 无状态 MoonTS WASM 实验室协议。浏览器只保存不透明的 hex 快照与 WAL
/// 字节；存储、查询、故障注入与恢复语义全部留在 MoonBit 核心。
suberror ProtocolError {
  Message(String)
}

///|
pub impl Show for ProtocolError with fn output(self : ProtocolError, logger : &Logger) -> Unit {
  match self {
    ProtocolError::Message(message) => logger.write_string(message)
  }
}

///|
fn arg(args : Array[String], index : Int, default : String) -> String {
  match args.get(index) {
    Some(value) => value
    None => default
  }
}

///|
fn parse_i64(text : String, name : String) -> Int64 raise ProtocolError {
  @string.parse_int64(text) catch { _ => raise ProtocolError::Message("invalid " + name) }
}

///|
fn parse_int(text : String, name : String) -> Int raise ProtocolError {
  let value = @string.parse_int64(text) catch { _ => raise ProtocolError::Message("invalid " + name) }
  value.to_int()
}

///|
fn parse_double(text : String, name : String) -> Double raise ProtocolError {
  @string.parse_double(text) catch { _ => raise ProtocolError::Message("invalid " + name) }
}

///|
fn hex_nibble(char : Char) -> Int raise ProtocolError {
  if char >= '0' && char <= '9' {
    return char.to_int() - '0'.to_int()
  }
  if char >= 'a' && char <= 'f' {
    return char.to_int() - 'a'.to_int() + 10
  }
  if char >= 'A' && char <= 'F' {
    return char.to_int() - 'A'.to_int() + 10
  }
  raise ProtocolError::Message("invalid hex digit")
}

///|
fn decode_hex(text : String) -> Bytes raise ProtocolError {
  let chars = text.to_array()
  if chars.length() % 2 != 0 {
    raise ProtocolError::Message("hex input must have an even length")
  }
  let out : Array[Byte] = []
  let mut index = 0
  while index < chars.length() {
    let high = hex_nibble(chars[index])
    let low = hex_nibble(chars[index + 1])
    out.push(((high << 4) | low).to_byte())
    index += 2
  }
  Bytes::from_array(out[:])
}

///|
fn encode_hex(data : Bytes) -> String {
  let digits = "0123456789abcdef".to_array()
  let out = StringBuilder::StringBuilder()
  for byte in data.iter() {
    let value = byte.to_int()
    out.write_char(digits[(value >> 4) & 15])
    out.write_char(digits[value & 15])
  }
  out.to_string()
}

///|
fn labels_json(labels : @core.Labels) -> Json {
  let fields : Map[String, Json] = Map([])
  for i in 0..<labels.names.length() {
    fields[labels.names[i]] = Json::string(labels.values[i])
  }
  Json::object(fields)
}

///|
pub fn series_json(series : @core.Series) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["metric"] = Json::string(series.key.metric)
  fields["labels"] = labels_json(series.key.labels)
  let samples : Array[Json] = []
  for chunk in series.chunks {
    for sample in chunk.samples {
      let point : Map[String, Json] = Map([])
      point["timestamp_ms"] = @json.to_json(sample.timestamp_ms)
      point["value"] = @json.to_json(sample.value)
      samples.push(Json::object(point))
    }
  }
  fields["samples"] = Json::array(samples)
  Json::object(fields)
}

///|
fn series_array_json(series : Array[@core.Series]) -> Json {
  Json::array(series.map(series_json))
}

///|
fn optional_string_json(value : String?) -> Json {
  match value {
    Some(text) => Json::string(text)
    None => Json::null()
  }
}

///|
fn state_json(snapshot : Bytes, wal : Bytes) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["snapshot_hex"] = Json::string(encode_hex(snapshot))
  fields["wal_hex"] = Json::string(encode_hex(wal))
  Json::object(fields)
}

///|
fn database_metrics(db : @core.Database, presumed_lost : Int) -> Json {
  let stats = db.stats()
  let mut encoded_bytes = 0
  for series in db.all_series() {
    for chunk in series.chunks {
      let encoded = @codec.encode_chunk(chunk) catch { _ => Bytes::from_array([]) }
      encoded_bytes += encoded.length()
    }
  }
  let total_samples = stats.sample_count + presumed_lost
  let total_raw = (stats.sample_count * 16) + (presumed_lost * 16)
  let compression_ratio = if encoded_bytes == 0 {
    0.0
  } else {
    total_raw.to_double() / encoded_bytes.to_double()
  }
  let saved_percent = if total_raw == 0 {
    0.0
  } else {
    (1.0 - encoded_bytes.to_double() / total_raw.to_double()) * 100.0
  }
  let fields : Map[String, Json] = Map([])
  fields["series_count"] = @json.to_json(stats.series_count)
  fields["chunk_count"] = @json.to_json(stats.chunk_count)
  fields["sample_count"] = @json.to_json(total_samples)
  fields["raw_bytes"] = @json.to_json(total_raw)
  fields["encoded_bytes"] = @json.to_json(encoded_bytes)
  fields["compression_ratio"] = @json.to_json(compression_ratio)
  fields["saved_percent"] = @json.to_json(saved_percent)
  Json::object(fields)
}

///|
fn chunk_metrics(db : @core.Database) -> Json {
  let out : Array[Json] = []
  let mut index = 0
  for series in db.all_series() {
    for chunk in series.chunks {
      let encoded = @codec.encode_chunk(chunk) catch { _ => Bytes::from_array([]) }
      let raw_bytes = chunk.samples.length() * 16
      let ratio = if encoded.length() == 0 {
        0.0
      } else {
        raw_bytes.to_double() / encoded.length().to_double()
      }
      let first = chunk.samples[0]
      let last = chunk.samples[chunk.samples.length() - 1]
      let fields : Map[String, Json] = Map([])
      fields["index"] = @json.to_json(index)
      fields["metric"] = Json::string(series.key.metric)
      fields["labels"] = labels_json(series.key.labels)
      fields["start_ms"] = @json.to_json(first.timestamp_ms)
      fields["end_ms"] = @json.to_json(last.timestamp_ms)
      fields["samples"] = @json.to_json(chunk.samples.length())
      fields["raw_bytes"] = @json.to_json(raw_bytes)
      fields["encoded_bytes"] = @json.to_json(encoded.length())
      fields["compression_ratio"] = @json.to_json(ratio)
      out.push(Json::object(fields))
      index += 1
    }
  }
  Json::array(out)
}

///|
fn read_u32(data : Bytes, offset : Int) -> UInt32 {
  data[offset].to_int().reinterpret_as_uint() |
  (data[offset + 1].to_int().reinterpret_as_uint() << 8) |
  (data[offset + 2].to_int().reinterpret_as_uint() << 16) |
  (data[offset + 3].to_int().reinterpret_as_uint() << 24)
}

///|
fn owned_slice(data : Bytes, start : Int, end : Int) -> Bytes {
  data.get_view(start=start, end=end).unwrap().to_owned()
}

///|
fn wal_metrics(data : Bytes, stopped_reason : String?) -> Json {
  let frames : Array[Json] = []
  let mut offset = 0
  let mut valid_frames = 0
  let mut rejected_frames = 0
  while offset < data.length() {
    let remaining = data.length() - offset
    if remaining < 4 {
      let fields : Map[String, Json] = Map([])
      fields["index"] = @json.to_json(frames.length())
      fields["offset"] = @json.to_json(offset)
      fields["length"] = @json.to_json(0)
      fields["payload_bytes"] = @json.to_json(0)
      fields["total_bytes"] = @json.to_json(remaining)
      fields["status"] = Json::string("truncated")
      frames.push(Json::object(fields))
      rejected_frames += 1
      break
    }
    let length = read_u32(data, offset).reinterpret_as_int()
    if length < 0 {
      let fields : Map[String, Json] = Map([])
      fields["index"] = @json.to_json(frames.length())
      fields["offset"] = @json.to_json(offset)
      fields["length"] = @json.to_json(length)
      fields["payload_bytes"] = @json.to_json(0)
      fields["total_bytes"] = @json.to_json(remaining)
      fields["status"] = Json::string("invalid_length")
      frames.push(Json::object(fields))
      rejected_frames += 1
      break
    }
    if length > remaining - 8 {
      let fields : Map[String, Json] = Map([])
      fields["index"] = @json.to_json(frames.length())
      fields["offset"] = @json.to_json(offset)
      fields["length"] = @json.to_json(length)
      fields["payload_bytes"] = @json.to_json((remaining - 4).max(0))
      fields["total_bytes"] = @json.to_json(remaining)
      fields["status"] = Json::string("truncated")
      frames.push(Json::object(fields))
      rejected_frames += 1
      break
    }
    let payload = owned_slice(data, offset + 4, offset + 4 + length)
    let stored = read_u32(data, offset + 4 + length)
    let actual = @codec.crc32(payload)
    let status = if stored == actual { "valid" } else { "crc_mismatch" }
    let fields : Map[String, Json] = Map([])
    fields["index"] = @json.to_json(frames.length())
    fields["offset"] = @json.to_json(offset)
    fields["length"] = @json.to_json(length)
    fields["payload_bytes"] = @json.to_json(length)
    fields["total_bytes"] = @json.to_json(length + 8)
    fields["status"] = Json::string(status)
    frames.push(Json::object(fields))
    if stored == actual {
      valid_frames += 1
      offset += length + 8
    } else {
      rejected_frames += 1
      break
    }
  }
  let fields : Map[String, Json] = Map([])
  fields["bytes"] = @json.to_json(data.length())
  fields["frame_count"] = @json.to_json(frames.length())
  fields["valid_frames"] = @json.to_json(valid_frames)
  fields["rejected_frames"] = @json.to_json(rejected_frames)
  fields["stopped_reason"] = optional_string_json(stopped_reason)
  fields["frames"] = Json::array(frames)
  Json::object(fields)
}

///|
fn load_database(
  snapshot_hex : String,
  wal_hex : String,
) -> (@core.Database, Bytes, @codec.WalRecovery) raise ProtocolError {
  let snapshot = decode_hex(snapshot_hex)
  let db = @codec.decode_database(snapshot) catch { error =>
    raise ProtocolError::Message("snapshot rejected: " + error.to_string())
  }
  let wal = decode_hex(wal_hex)
  let recovery = @codec.recover_wal(wal)
  for entry in recovery.entries {
    db.append(entry.metric, entry.labels, entry.timestamp_ms, entry.value) catch { error =>
      raise ProtocolError::Message("WAL replay rejected: " + error.to_string())
    }
  }
  (db, wal, recovery)
}

///|
fn protocol_write(args : Array[String]) -> Json raise ProtocolError {
  let points = parse_int(arg(args, 2, "180"), "sample count").max(1).min(10000)
  let metric = arg(args, 3, "requests")
  let start_ms = parse_i64(arg(args, 4, "0"), "start timestamp")
  let step_ms = parse_i64(arg(args, 5, "1000"), "step")
  let base = parse_double(arg(args, 6, "50"), "base value")
  let amplitude = parse_double(arg(args, 7, "10"), "amplitude")
  let seed = parse_int(arg(args, 8, "7"), "seed")
  if metric.length() == 0 {
    raise ProtocolError::Message("metric name must not be empty")
  }
  if step_ms <= 0 {
    raise ProtocolError::Message("step must be positive")
  }
  let labels = @core.Labels::new([("host", "web"), ("job", "lab")]) catch { error =>
    raise ProtocolError::Message(error.to_string())
  }
  let db = @core.Database::default()
  let snapshot = @codec.encode_database(@core.Database::default()) catch { error =>
    raise ProtocolError::Message(error.to_string())
  }
  let wal_buffer : Array[Byte] = []
  let mut index = 0
  while index < points {
    let wave = @math.sin(index.to_double() / 8.0) * amplitude
    let noise = ((index * 37 + seed) % 11).to_double() / 10.0
    let value = base + wave + noise
    let timestamp = start_ms + index.to_int64() * step_ms
    db.append(metric, labels, timestamp, value) catch { error =>
      raise ProtocolError::Message(error.to_string())
    }
    let entry : @codec.WalEntry = { metric, labels, timestamp_ms: timestamp, value }
    wal_buffer.append(@codec.encode_wal_frame(entry).to_array())
    index += 1
  }
  let wal = Bytes::from_array(wal_buffer[:])
  let selected = db.select(metric, [("host", "web")], start_ms, start_ms + (points - 1).to_int64() * step_ms)
  let fields : Map[String, Json] = Map([])
  fields["protocol"] = Json::string("moonts-web-v2")
  fields["command"] = Json::string("write")
  fields["metric"] = Json::string(metric)
  fields["points"] = @json.to_json(points)
  fields["state"] = state_json(snapshot, wal)
  fields["metrics"] = database_metrics(db, 0)
  fields["chunks"] = chunk_metrics(db)
  fields["wal"] = wal_metrics(wal, None)
  fields["series"] = series_array_json(selected)
  Json::object(fields)
}

///|
fn percentile(values : Array[Double], percentile_value : Int) -> Double {
  if values.length() == 0 {
    return 0.0
  }
  let sorted = values.copy()
  sorted.sort_by(fn(a, b) { a.compare(b) })
  let rank = (percentile_value * sorted.length() + 99) / 100
  sorted[(rank - 1).max(0).min(sorted.length() - 1)]
}

///|
fn protocol_query(args : Array[String]) -> Json raise ProtocolError {
  let snapshot_hex = arg(args, 2, "")
  let wal_hex = arg(args, 3, "")
  let expression = arg(args, 4, "rate(requests[5s])")
  let eval_ms = parse_i64(arg(args, 5, "0"), "evaluation timestamp")
  let runs = parse_int(arg(args, 6, "5"), "query runs").max(1).min(100)
  let (db, wal, recovery) = load_database(snapshot_hex, wal_hex)
  let expr = @promql.parse(expression) catch { error =>
    raise ProtocolError::Message(error.to_string())
  }
  let mut result : Array[@core.Series] = []
  let timings : Array[Double] = []
  let mut run_index = 0
  while run_index < runs {
    let clock = @bench.monotonic_clock_start()
    result = @promql.eval(db, expr, eval_ms) catch { error =>
      raise ProtocolError::Message(error.to_string())
    }
    let elapsed_ms = @bench.monotonic_clock_end(clock) / 1000.0
    timings.push(elapsed_ms)
    run_index += 1
  }
  let p95 = percentile(timings, 95)
  let p50 = percentile(timings, 50)
  let mut result_points = 0
  for series in result {
    for chunk in series.chunks {
      result_points += chunk.samples.length()
    }
  }
  let query_fields : Map[String, Json] = Map([])
  query_fields["expression"] = Json::string(expression)
  query_fields["eval_ms"] = @json.to_json(eval_ms)
  query_fields["runs"] = @json.to_json(runs)
  query_fields["result_points"] = @json.to_json(result_points)
  query_fields["samples_ms"] = Json::array(timings.map((value) => @json.to_json(value)))
  query_fields["p50_ms"] = @json.to_json(p50)
  query_fields["p95_ms"] = @json.to_json(p95)
  let fields : Map[String, Json] = Map([])
  fields["protocol"] = Json::string("moonts-web-v2")
  fields["command"] = Json::string("query")
  fields["state"] = state_json(decode_hex(snapshot_hex), wal)
  fields["series"] = series_array_json(result)
  fields["query"] = Json::object(query_fields)
  fields["metrics"] = database_metrics(db, 0)
  fields["chunks"] = chunk_metrics(db)
  fields["wal"] = wal_metrics(wal, recovery.stopped_reason)
  Json::object(fields)
}

///|
fn inject_fault(data : Bytes, mode : String) -> Bytes raise ProtocolError {
  match mode {
    "torn" => {
      if data.length() <= 3 {
        raise ProtocolError::Message("WAL is too short to tear")
      }
      owned_slice(data, 0, data.length() - 3)
    }
    "crc" => {
      let mut offset = 0
      let mut last_start = -1
      let mut last_length = 0
      while offset < data.length() {
        if data.length() - offset < 4 {
          break
        }
        let length = read_u32(data, offset).reinterpret_as_int()
        if length < 0 || length > data.length() - offset - 8 {
          break
        }
        last_start = offset
        last_length = length
        offset += length + 8
      }
      if last_start < 0 || last_length <= 0 {
        raise ProtocolError::Message("WAL has no complete frame to corrupt")
      }
      let bytes = data.to_array()
      let payload_index = last_start + 4
      bytes[payload_index] = (bytes[payload_index].to_int() ^ 1).to_byte()
      Bytes::from_array(bytes[:])
    }
    _ => raise ProtocolError::Message("fault mode must be 'torn' or 'crc'")
  }
}

///|
fn protocol_fault(args : Array[String]) -> Json raise ProtocolError {
  let snapshot_hex = arg(args, 2, "")
  let wal_hex = arg(args, 3, "")
  let mode = arg(args, 4, "torn")
  let (db, wal, recovery) = load_database(snapshot_hex, wal_hex)
  if recovery.stopped_reason is Some(_) {
    raise ProtocolError::Message("WAL already contains an invalid frame")
  }
  let snapshot = decode_hex(snapshot_hex)
  let damaged = inject_fault(wal, mode)
  let damaged_recovery = @codec.recover_wal(damaged)
  let injected_bytes = if mode == "torn" { wal.length() - damaged.length() } else { 1 }
  let fault_fields : Map[String, Json] = Map([])
  fault_fields["mode"] = Json::string(mode)
  fault_fields["injected_bytes"] = @json.to_json(injected_bytes)
  fault_fields["stopped_reason"] = optional_string_json(damaged_recovery.stopped_reason)
  let fields : Map[String, Json] = Map([])
  fields["protocol"] = Json::string("moonts-web-v2")
  fields["command"] = Json::string("fault")
  fields["state"] = state_json(snapshot, damaged)
  fields["fault"] = Json::object(fault_fields)
  fields["metrics"] = database_metrics(db, 0)
  fields["chunks"] = chunk_metrics(db)
  fields["wal"] = wal_metrics(damaged, damaged_recovery.stopped_reason)
  fields["series"] = series_array_json(db.all_series())
  Json::object(fields)
}

///|
fn recovery_timeline(
  recovery : @codec.WalRecovery,
  wal_bytes : Int,
  sample_count : Int,
) -> Json {
  let accepted = recovery.entries.length()
  let rejected = match recovery.stopped_reason {
    Some(_) => 1
    None => 0
  }
  let scan : Map[String, Json] = Map([])
  scan["phase"] = Json::string("scan")
  scan["title"] = Json::string("扫描 WAL 帧")
  scan["detail"] = Json::string("读取 " + wal_bytes.to_string() + " 字节，验证帧长度与 CRC")
  let verify : Map[String, Json] = Map([])
  verify["phase"] = Json::string("verify")
  verify["title"] = Json::string("校验完整性")
  verify["detail"] = Json::string(
    "接受 " + accepted.to_string() + " 帧，拒绝 " + rejected.to_string() + " 帧",
  )
  verify["stopped_reason"] = optional_string_json(recovery.stopped_reason)
  let replay : Map[String, Json] = Map([])
  replay["phase"] = Json::string("replay")
  replay["title"] = Json::string("重放有效前缀")
  replay["detail"] = Json::string("追加 " + sample_count.to_string() + " 个 WAL 样本")
  let checkpoint : Map[String, Json] = Map([])
  checkpoint["phase"] = Json::string("checkpoint")
  checkpoint["title"] = Json::string("检查点并截断 WAL")
  checkpoint["detail"] = Json::string("写入新 snapshot，WAL 截断至 0 字节")
  Json::array([Json::object(scan), Json::object(verify), Json::object(replay), Json::object(checkpoint)])
}

///|
fn protocol_recover(args : Array[String]) -> Json raise ProtocolError {
  let snapshot_hex = arg(args, 2, "")
  let wal_hex = arg(args, 3, "")
  let (db, wal, recovery) = load_database(snapshot_hex, wal_hex)
  let rejected_frames = match recovery.stopped_reason {
    Some(_) => 1
    None => 0
  }
  let snapshot = @codec.encode_database(db) catch { error =>
    raise ProtocolError::Message(error.to_string())
  }
  let empty_wal = Bytes::from_array([])
  let recovery_fields : Map[String, Json] = Map([])
  recovery_fields["accepted_frames"] = @json.to_json(recovery.entries.length())
  recovery_fields["rejected_frames"] = @json.to_json(rejected_frames)
  recovery_fields["consumed_bytes"] = @json.to_json(recovery.consumed_bytes)
  recovery_fields["total_bytes"] = @json.to_json(wal.length())
  recovery_fields["timeline"] = recovery_timeline(recovery, wal.length(), recovery.entries.length())
  let fields : Map[String, Json] = Map([])
  fields["protocol"] = Json::string("moonts-web-v2")
  fields["command"] = Json::string("recover")
  fields["state"] = state_json(snapshot, empty_wal)
  fields["before"] = database_metrics(db, rejected_frames)
  fields["after"] = database_metrics(db, 0)
  fields["lost_samples"] = @json.to_json(rejected_frames)
  fields["stopped_reason"] = optional_string_json(recovery.stopped_reason)
  fields["recovery"] = Json::object(recovery_fields)
  fields["input_wal"] = wal_metrics(wal, recovery.stopped_reason)
  fields["output_wal"] = wal_metrics(empty_wal, None)
  fields["chunks"] = chunk_metrics(db)
  fields["series"] = series_array_json(db.all_series())
  Json::object(fields)
}

///|
pub fn run(args : Array[String]) -> Json raise ProtocolError {
  if args.length() < 2 {
    raise ProtocolError::Message("missing command")
  }
  match args[1] {
    "write" => protocol_write(args)
    "query" => protocol_query(args)
    "fault" => protocol_fault(args)
    "recover" => protocol_recover(args)
    _ => raise ProtocolError::Message("unknown v2 command")
  }
}

pub extend ProtocolError with Show::{to_string, output}
