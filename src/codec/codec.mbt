///|
/// Binary primitives and compressed chunk/WAL codecs for MoonTS.

///|
pub(all) suberror CodecError {
  UnexpectedEof
  VarintOverflow
  InvalidUtf8
  BadMagic
  BadVersion(Int32)
  CrcMismatch(UInt32, UInt32)
  EmptyChunk
  InvalidEncoding(String)
} derive(Eq, Debug)

///|
pub impl Show for CodecError with fn output(self : CodecError, logger : &Logger) -> Unit {
  match self {
    UnexpectedEof => logger.write_string("unexpected end of input")
    VarintOverflow => logger.write_string("varint overflow")
    InvalidUtf8 => logger.write_string("invalid UTF-8")
    BadMagic => logger.write_string("bad magic")
    BadVersion(version) => {
      logger.write_string("unsupported version: ")
      logger.write_string(version.to_string())
    }
    CrcMismatch(expected, actual) => {
      logger.write_string("CRC mismatch: expected ")
      logger.write_string(expected.to_string())
      logger.write_string(", got ")
      logger.write_string(actual.to_string())
    }
    EmptyChunk => logger.write_string("cannot encode an empty chunk")
    InvalidEncoding(message) => {
      logger.write_string("invalid encoding: ")
      logger.write_string(message)
    }
  }
}

///|
pub struct Reader {
  data : Bytes
  mut pos : Int
}

///|
pub fn Reader::new(data : Bytes) -> Reader {
  { data, pos: 0 }
}

///|
pub fn Reader::remaining(self : Reader) -> Int {
  self.data.length() - self.pos
}

///|
pub fn Reader::read_byte(self : Reader) -> Byte raise CodecError {
  match self.data.get(self.pos) {
    Some(value) => {
      self.pos += 1
      value
    }
    None => raise CodecError::UnexpectedEof
  }
}

///|
pub fn Reader::read_u8(self : Reader) -> Byte raise CodecError {
  self.read_byte()
}

///|
pub fn Reader::read_u32_le(self : Reader) -> UInt32 raise CodecError {
  let b0 = self.read_byte().to_int().reinterpret_as_uint()
  let b1 = self.read_byte().to_int().reinterpret_as_uint()
  let b2 = self.read_byte().to_int().reinterpret_as_uint()
  let b3 = self.read_byte().to_int().reinterpret_as_uint()
  b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

///|
pub fn Reader::read_i64_le(self : Reader) -> Int64 raise CodecError {
  let mut bits = 0UL
  for i in 0..<8 {
    bits = bits | (self.read_byte().to_uint64() << (i * 8))
  }
  bits.reinterpret_as_int64()
}

///|
pub fn Reader::read_f64_le(self : Reader) -> Double raise CodecError {
  let mut bits = 0UL
  for i in 0..<8 {
    bits = bits | (self.read_byte().to_uint64() << (i * 8))
  }
  bits.reinterpret_as_double()
}

///|
pub fn Reader::read_varint(self : Reader) -> Int32 raise CodecError {
  let mut result = 0U
  let mut shift = 0
  while true {
    let byte = self.read_byte().to_int()
    if shift == 28 && (byte & 0xF0) != 0 {
      raise CodecError::VarintOverflow
    }
    result = result | ((byte & 0x7F).reinterpret_as_uint() << shift)
    if byte < 0x80 {
      return result.reinterpret_as_int()
    }
    shift += 7
    if shift >= 32 {
      raise CodecError::VarintOverflow
    }
  }
  raise CodecError::VarintOverflow
}

///|
pub fn Reader::read_varint64(self : Reader) -> UInt64 raise CodecError {
  let mut result = 0UL
  let mut shift = 0
  while true {
    let byte = self.read_byte().to_int()
    if shift == 63 && (byte & 0xFE) != 0 {
      raise CodecError::VarintOverflow
    }
    result = result | ((byte & 0x7F).to_uint64() << shift)
    if byte < 0x80 {
      return result
    }
    shift += 7
    if shift >= 64 {
      raise CodecError::VarintOverflow
    }
  }
  raise CodecError::VarintOverflow
}

///|
pub fn Reader::read_zigzag64(self : Reader) -> Int64 raise CodecError {
  let value = self.read_varint64()
  ((value >> 1) ^ (0UL - (value & 1UL))).reinterpret_as_int64()
}

///|
pub fn Reader::read_string(self : Reader) -> String raise CodecError {
  let length = self.read_varint()
  if length < 0 || length > self.remaining() {
    raise CodecError::UnexpectedEof
  }
  let view = slice(self.data, self.pos, self.pos + length)
  self.pos += length
  @utf8.decode(view) catch { _ => raise CodecError::InvalidUtf8 }
}

///|
pub fn Reader::read_bytes(self : Reader, length : Int) -> Bytes raise CodecError {
  if length < 0 || length > self.remaining() {
    raise CodecError::UnexpectedEof
  }
  let value = slice(self.data, self.pos, self.pos + length)
  self.pos += length
  value
}

///|
pub fn write_u8(buf : Array[Byte], value : Byte) -> Unit {
  buf.push(value)
}

///|
pub fn write_u32_le(buf : Array[Byte], value : UInt32) -> Unit {
  for i in 0..<4 {
    buf.push(((value >> (i * 8)) & 0xFFU).reinterpret_as_int().to_byte())
  }
}

///|
pub fn write_i64_le(buf : Array[Byte], value : Int64) -> Unit {
  let bits = value.reinterpret_as_uint64()
  for i in 0..<8 {
    buf.push(((bits >> (i * 8)) & 0xFFUL).to_int().to_byte())
  }
}

///|
pub fn write_f64_le(buf : Array[Byte], value : Double) -> Unit {
  let bits = value.reinterpret_as_uint64()
  for i in 0..<8 {
    buf.push(((bits >> (i * 8)) & 0xFFUL).to_int().to_byte())
  }
}

///|
pub fn write_varint(buf : Array[Byte], value : Int32) -> Unit {
  let mut remaining = value.reinterpret_as_uint()
  while remaining >= 0x80U {
    buf.push(((remaining & 0x7FU) | 0x80U).reinterpret_as_int().to_byte())
    remaining = remaining >> 7
  }
  buf.push(remaining.reinterpret_as_int().to_byte())
}

///|
pub fn write_varint64(buf : Array[Byte], value : UInt64) -> Unit {
  let mut remaining = value
  while remaining >= 0x80UL {
    buf.push(((remaining & 0x7FUL) | 0x80UL).to_int().to_byte())
    remaining = remaining >> 7
  }
  buf.push(remaining.to_int().to_byte())
}

///|
pub fn write_zigzag64(buf : Array[Byte], value : Int64) -> Unit {
  let encoded = (value.reinterpret_as_uint64() << 1) ^ (value >> 63).reinterpret_as_uint64()
  write_varint64(buf, encoded)
}

///|
pub fn write_string(buf : Array[Byte], value : String) -> Unit {
  let bytes = @utf8.encode(value)
  write_varint(buf, bytes.length())
  for byte in bytes.iter() {
    buf.push(byte)
  }
}

///|
let crc32_table : FixedArray[UInt32] = {
  let table = FixedArray::make(256, 0U)
  for i in 0..<256 {
    let mut value = i.reinterpret_as_uint()
    for _ in 0..<8 {
      value = if (value & 1U) == 1U { (value >> 1) ^ 0xEDB88320U } else { value >> 1 }
    }
    table[i] = value
  }
  table
}

///|
pub fn crc32(data : Bytes) -> UInt32 {
  let mut value = 0xFFFFFFFFU
  for byte in data.iter() {
    value = crc32_table[((value ^ byte.to_int().reinterpret_as_uint()) & 0xFFU).reinterpret_as_int()] ^ (value >> 8)
  }
  value ^ 0xFFFFFFFFU
}

///|
fn push_magic(buf : Array[Byte], magic : String) -> Unit {
  for byte in @utf8.encode(magic) {
    buf.push(byte)
  }
}

///|
fn check_magic(data : Bytes, magic : String) -> Unit raise CodecError {
  let bytes = @utf8.encode(magic)
  if data.length() < bytes.length() {
    raise CodecError::BadMagic
  }
  for i in 0..<bytes.length() {
    if data[i] != bytes[i] {
      raise CodecError::BadMagic
    }
  }
}

fn slice(data : Bytes, start : Int, end : Int) -> Bytes raise CodecError {
  match data.get_view(start=start, end=end) {
    Some(view) => view.to_owned()
    None => raise CodecError::UnexpectedEof
  }
}

///|
pub fn encode_chunk(chunk : @core.Chunk) -> Bytes raise CodecError {
  if chunk.samples.length() == 0 {
    raise CodecError::EmptyChunk
  }
  if !finite64(chunk.samples[0].value) {
    raise CodecError::InvalidEncoding("non-finite sample value")
  }
  for i in 1..<chunk.samples.length() {
    if chunk.samples[i].timestamp_ms < chunk.samples[i - 1].timestamp_ms {
      raise CodecError::InvalidEncoding("decreasing sample timestamp")
    }
    if !finite64(chunk.samples[i].value) {
      raise CodecError::InvalidEncoding("non-finite sample value")
    }
  }
  let buf : Array[Byte] = []
  push_magic(buf, "MTS1")
  write_u8(buf, 1)
  write_u8(buf, 1)
  write_u32_le(buf, chunk.samples.length().reinterpret_as_uint())
  write_i64_le(buf, chunk.samples[0].timestamp_ms)
  write_f64_le(buf, chunk.samples[0].value)
  for i in 1..<chunk.samples.length() {
    let timestamp = chunk.samples[i].timestamp_ms
    let previous = chunk.samples[i - 1].timestamp_ms
    let previous_delta = if i >= 2 { previous - chunk.samples[i - 2].timestamp_ms } else { 0L }
    write_zigzag64(buf, timestamp - previous - previous_delta)
    let previous_bits = chunk.samples[i - 1].value.reinterpret_as_uint64()
    let xor = previous_bits ^ chunk.samples[i].value.reinterpret_as_uint64()
    if xor == 0UL {
      write_u8(buf, 0)
    } else {
      let mut low = 0
      while low < 8 && ((xor >> (low * 8)) & 0xFFUL) == 0UL {
        low += 1
      }
      let mut high = 7
      while high >= 0 && ((xor >> (high * 8)) & 0xFFUL) == 0UL {
        high -= 1
      }
      write_u8(buf, 1)
      write_u8(buf, (high - low + 1).to_byte())
      write_u8(buf, low.to_byte())
      for byte_index in low..<(high + 1) {
        buf.push(((xor >> (byte_index * 8)) & 0xFFUL).to_int().to_byte())
      }
    }
  }
  let body = Bytes::from_array(buf[:])
  write_u32_le(buf, crc32(body))
  Bytes::from_array(buf[:])
}

fn finite64(value : Double) -> Bool {
  let bits = value.reinterpret_as_uint64()
  (bits & 0x7FF0000000000000UL) != 0x7FF0000000000000UL
}

///|
pub fn decode_chunk(data : Bytes) -> @core.Chunk raise CodecError {
  if data.length() < 22 {
    raise CodecError::UnexpectedEof
  }
  check_magic(data, "MTS1")
  if data[4] != 1 {
    raise CodecError::BadVersion(data[4].to_int())
  }
  if data[5] != 1 {
    raise CodecError::InvalidEncoding("unknown chunk codec")
  }
  let body = slice(data, 0, data.length() - 4)
  let expected = slice(data, data.length() - 4, data.length())
  let crc_reader = Reader::new(expected)
  let stored_crc = crc_reader.read_u32_le()
  let actual_crc = crc32(body)
  if stored_crc != actual_crc {
    raise CodecError::CrcMismatch(stored_crc, actual_crc)
  }
  let reader = Reader::new(body)
  let _ = reader.read_byte()
  let _ = reader.read_byte()
  let _ = reader.read_byte()
  let _ = reader.read_byte()
  let _ = reader.read_byte()
  let _ = reader.read_byte()
  let count = reader.read_u32_le().reinterpret_as_int()
  if count <= 0 {
    raise CodecError::EmptyChunk
  }
  if count > reader.remaining() + 1 {
    raise CodecError::InvalidEncoding("sample count exceeds payload")
  }
  let first_timestamp = reader.read_i64_le()
  let first_value = reader.read_f64_le()
  if !finite64(first_value) {
    raise CodecError::InvalidEncoding("non-finite sample value")
  }
  let samples : Array[@core.Sample] = [{ timestamp_ms: first_timestamp, value: first_value }]
  let mut previous_timestamp = first_timestamp
  let mut previous_delta = 0L
  for _ in 1..<count {
    let delta = reader.read_zigzag64()
    let timestamp = previous_timestamp + previous_delta + delta
    let flag = reader.read_byte()
    let value = match flag {
      0 => samples[samples.length() - 1].value
      1 => {
        let length = reader.read_byte().to_int()
        let offset = reader.read_byte().to_int()
        if length < 1 || length > 8 || offset < 0 || offset + length > 8 {
          raise CodecError::InvalidEncoding("invalid XOR byte range")
        }
        let mut xor = 0UL
        for i in 0..<length {
          xor = xor | (reader.read_byte().to_uint64() << ((offset + i) * 8))
        }
        (samples[samples.length() - 1].value.reinterpret_as_uint64() ^ xor).reinterpret_as_double()
      }
      _ => raise CodecError::InvalidEncoding("invalid XOR flag")
    }
    if timestamp < previous_timestamp {
      raise CodecError::InvalidEncoding("decreasing sample timestamp")
    }
    if !finite64(value) {
      raise CodecError::InvalidEncoding("non-finite sample value")
    }
    samples.push({ timestamp_ms: timestamp, value })
    previous_delta = timestamp - previous_timestamp
    previous_timestamp = timestamp
  }
  if reader.remaining() != 0 {
    raise CodecError::InvalidEncoding("trailing bytes in chunk")
  }
  { start_ms: first_timestamp, samples }
}

///|
pub fn chunk_compression_ratio(samples : Array[@core.Sample]) -> Double {
  if samples.length() == 0 {
    return 1.0
  }
  let encoded = encode_chunk({ start_ms: samples[0].timestamp_ms, samples }) catch { _ => return 1.0 }
  (samples.length().to_double() * 16.0) / encoded.length().to_double()
}

///|
fn bytes_equal(left : Bytes, right : Bytes) -> Bool {
  if left.length() != right.length() {
    return false
  }
  for i in 0..<left.length() {
    if left[i] != right[i] {
      return false
    }
  }
  true
}

///|
fn sha256_bytes(data : Bytes) -> Bytes {
  let digest = @crypto.sha256(data)
  let out : Array[Byte] = []
  for byte in digest.iter() {
    out.push(byte)
  }
  Bytes::from_array(out[:])
}

///|
pub(all) struct WalCheckpoint {
  offset_bytes : UInt64
  prefix_sha256 : Bytes
} derive(Eq, Debug)

///|
pub(all) struct DatabaseSnapshot {
  database : @core.Database
  wal_checkpoint : WalCheckpoint?
}

///|
pub fn wal_checkpoint(data : Bytes, offset_bytes : UInt64) -> WalCheckpoint raise CodecError {
  if offset_bytes > data.length().to_uint64() {
    raise CodecError::InvalidEncoding("WAL checkpoint offset exceeds input")
  }
  let prefix = slice(data, 0, offset_bytes.to_int())
  { offset_bytes, prefix_sha256: sha256_bytes(prefix) }
}

///|
fn encode_database_body(buf : Array[Byte], db : @core.Database) -> Unit raise CodecError {
  let entries = db.series.to_array()
  entries.sort_by(fn(a, b) { a.0.lexical_compare(b.0) })
  write_u32_le(buf, entries.length().reinterpret_as_uint())
  for (_, series) in entries {
    write_string(buf, series.key.metric)
    write_varint(buf, series.key.labels.names.length())
    for i in 0..<series.key.labels.names.length() {
      write_string(buf, series.key.labels.names[i])
      write_string(buf, series.key.labels.values[i])
    }
    write_u32_le(buf, series.chunks.length().reinterpret_as_uint())
    for chunk in series.chunks {
      let encoded = encode_chunk(chunk)
      write_u32_le(buf, encoded.length().reinterpret_as_uint())
      for byte in encoded.iter() {
        buf.push(byte)
      }
    }
  }
}

///|
pub fn encode_database_with_checkpoint(
  db : @core.Database,
  checkpoint : WalCheckpoint?,
) -> Bytes raise CodecError {
  let buf : Array[Byte] = []
  match checkpoint {
    Some(checkpoint) => {
      if checkpoint.prefix_sha256.length() != 32 {
        raise CodecError::InvalidEncoding("WAL checkpoint hash must be 32 bytes")
      }
      push_magic(buf, "MTSDB002")
      write_u8(buf, 1)
      write_varint64(buf, checkpoint.offset_bytes)
      for byte in checkpoint.prefix_sha256.iter() {
        buf.push(byte)
      }
    }
    None => push_magic(buf, "MTSDB001")
  }
  encode_database_body(buf, db)
  Bytes::from_array(buf[:])
}

///|
pub fn encode_database(db : @core.Database) -> Bytes raise CodecError {
  encode_database_with_checkpoint(db, None)
}

///|
fn decode_database_body(reader : Reader, db : @core.Database) -> Unit raise CodecError {
  let series_count = reader.read_u32_le().reinterpret_as_int()
  if series_count < 0 || series_count > reader.remaining() {
    raise CodecError::InvalidEncoding("invalid series count")
  }
  for _ in 0..<series_count {
    let metric = reader.read_string()
    let label_count = reader.read_varint()
    if label_count < 0 || label_count > reader.remaining() {
      raise CodecError::InvalidEncoding("invalid label count")
    }
    let pairs : Array[(String, String)] = []
    for _ in 0..<label_count {
      pairs.push((reader.read_string(), reader.read_string()))
    }
    let labels = @core.Labels::new(pairs) catch { _ => raise CodecError::InvalidEncoding("invalid labels") }
    let chunk_count = reader.read_u32_le().reinterpret_as_int()
    if chunk_count < 0 || chunk_count > reader.remaining() {
      raise CodecError::InvalidEncoding("invalid chunk count")
    }
    for _ in 0..<chunk_count {
      let length = reader.read_u32_le().reinterpret_as_int()
      let chunk = decode_chunk(reader.read_bytes(length))
      for sample in chunk.samples {
        db.append(metric, labels, sample.timestamp_ms, sample.value) catch { _ =>
          raise CodecError::InvalidEncoding("snapshot contains invalid sample order")
        }
      }
    }
  }
}

///|
pub fn decode_database_with_checkpoint(data : Bytes) -> DatabaseSnapshot raise CodecError {
  if data.length() < 12 {
    raise CodecError::UnexpectedEof
  }
  let reader = Reader::new(data)
  let magic = reader.read_bytes(8)
  let wal_checkpoint = if magic == b"MTSDB001" {
    None
  } else if magic == b"MTSDB002" {
    match reader.read_u8() {
      0 => None
      1 => Some({
        offset_bytes: reader.read_varint64(),
        prefix_sha256: reader.read_bytes(32),
      })
      _ => raise CodecError::InvalidEncoding("invalid snapshot checkpoint flag")
    }
  } else {
    raise CodecError::BadMagic
  }
  let database = @core.Database::default()
  decode_database_body(reader, database)
  if reader.remaining() != 0 {
    raise CodecError::InvalidEncoding("trailing bytes in snapshot")
  }
  { database, wal_checkpoint }
}

///|
pub fn decode_database(data : Bytes) -> @core.Database raise CodecError {
  decode_database_with_checkpoint(data).database
}

///|
pub(all) struct WalEntry {
  metric : String
  labels : @core.Labels
  timestamp_ms : Int64
  value : Double
} derive(Eq, Debug)

///|
pub fn encode_wal_entry(entry : WalEntry) -> Bytes {
  let buf : Array[Byte] = []
  write_string(buf, entry.metric)
  write_varint(buf, entry.labels.names.length())
  for i in 0..<entry.labels.names.length() {
    write_string(buf, entry.labels.names[i])
    write_string(buf, entry.labels.values[i])
  }
  write_i64_le(buf, entry.timestamp_ms)
  write_f64_le(buf, entry.value)
  Bytes::from_array(buf[:])
}

///|
pub fn decode_wal_entry(data : Bytes) -> WalEntry raise CodecError {
  let reader = Reader::new(data)
  let metric = reader.read_string()
  let label_count = reader.read_varint()
  if label_count < 0 || label_count > reader.remaining() {
    raise CodecError::InvalidEncoding("invalid label count")
  }
  let names : Array[String] = []
  let values : Array[String] = []
  let pairs : Array[(String, String)] = []
  for _ in 0..<label_count {
    let name = reader.read_string()
    let value = reader.read_string()
    names.push(name)
    values.push(value)
    pairs.push((name, value))
  }
  let labels = @core.Labels::new(pairs) catch {
    _ => raise CodecError::InvalidEncoding("invalid labels")
  }
  let timestamp_ms = reader.read_i64_le()
  let value = reader.read_f64_le()
  if reader.remaining() != 0 {
    raise CodecError::InvalidEncoding("trailing bytes in WAL entry")
  }
  { metric, labels, timestamp_ms, value }
}

///|
pub fn encode_wal_frame(entry : WalEntry) -> Bytes {
  let payload = encode_wal_entry(entry)
  let buf : Array[Byte] = []
  write_u32_le(buf, payload.length().reinterpret_as_uint())
  for byte in payload.iter() {
    buf.push(byte)
  }
  write_u32_le(buf, crc32(payload))
  Bytes::from_array(buf[:])
}

///|
pub(all) struct WalRecovery {
  entries : Array[WalEntry]
  consumed_bytes : Int
  stopped_reason : String?
  checkpoint_error : Bool
} derive(Eq, Debug)

fn owned_slice(data : Bytes, start : Int, end : Int) -> Bytes {
  data.get_view(start=start, end=end).unwrap().to_owned()
}

fn read_u32_unchecked(data : Bytes, offset : Int) -> UInt32 {
  data[offset].to_int().reinterpret_as_uint() |
  (data[offset + 1].to_int().reinterpret_as_uint() << 8) |
  (data[offset + 2].to_int().reinterpret_as_uint() << 16) |
  (data[offset + 3].to_int().reinterpret_as_uint() << 24)
}

///|
fn recover_wal_from_offset(data : Bytes, start_offset : Int) -> WalRecovery {
  let entries : Array[WalEntry] = []
  let mut offset = start_offset
  while offset < data.length() {
    if data.length() - offset < 4 {
      return { entries, consumed_bytes: offset, stopped_reason: Some("truncated frame length"), checkpoint_error: false }
    }
    let length = read_u32_unchecked(data, offset).reinterpret_as_int()
    if length < 0 || data.length() - offset < 8 || length > data.length() - offset - 8 {
      return { entries, consumed_bytes: offset, stopped_reason: Some("truncated frame payload"), checkpoint_error: false }
    }
    let payload = owned_slice(data, offset + 4, offset + 4 + length)
    let stored = read_u32_unchecked(data, offset + 4 + length)
    let actual = crc32(payload)
    if stored != actual {
      return { entries, consumed_bytes: offset, stopped_reason: Some("frame CRC mismatch"), checkpoint_error: false }
    }
    let entry = decode_wal_entry(payload) catch { error =>
      return { entries, consumed_bytes: offset, stopped_reason: Some(error.to_string()), checkpoint_error: false }
    }
    entries.push(entry)
    offset += 8 + length
  }
  { entries, consumed_bytes: offset, stopped_reason: None, checkpoint_error: false }
}

///|
pub fn recover_wal(data : Bytes) -> WalRecovery {
  recover_wal_from_offset(data, 0)
}

///|
pub fn recover_wal_from_checkpoint(
  data : Bytes,
  checkpoint : WalCheckpoint?,
) -> WalRecovery {
  match checkpoint {
    None => recover_wal(data)
    Some(checkpoint) => {
      if checkpoint.prefix_sha256.length() != 32 {
        return {
          entries: [],
          consumed_bytes: 0,
          stopped_reason: Some("invalid WAL checkpoint hash length"),
          checkpoint_error: true,
        }
      }
      if data.length() == 0 {
        if checkpoint.offset_bytes == 0UL &&
          !bytes_equal(checkpoint.prefix_sha256, sha256_bytes(b"")) {
          return {
            entries: [],
            consumed_bytes: 0,
            stopped_reason: Some("WAL checkpoint prefix hash mismatch"),
            checkpoint_error: true,
          }
        }
        return { entries: [], consumed_bytes: 0, stopped_reason: None, checkpoint_error: false }
      }
      if checkpoint.offset_bytes > data.length().to_uint64() {
        return {
          entries: [],
          consumed_bytes: 0,
          stopped_reason: Some("WAL checkpoint offset exceeds WAL length"),
          checkpoint_error: true,
        }
      }
      let offset = checkpoint.offset_bytes.to_int()
      let actual = sha256_bytes(owned_slice(data, 0, offset))
      if !bytes_equal(checkpoint.prefix_sha256, actual) {
        return {
          entries: [],
          consumed_bytes: 0,
          stopped_reason: Some("WAL checkpoint prefix hash mismatch"),
          checkpoint_error: true,
        }
      }
      recover_wal_from_offset(data, offset)
    }
  }
}

pub extend CodecError with Eq::{equal, not_equal}
pub extend CodecError with @debug.Debug::{to_repr}
pub extend CodecError with Show::{to_string, output}
pub extend WalEntry with Eq::{equal, not_equal}
pub extend WalEntry with @debug.Debug::{to_repr}
pub extend WalRecovery with Eq::{equal, not_equal}
pub extend WalRecovery with @debug.Debug::{to_repr}
pub extend WalCheckpoint with Eq::{equal, not_equal}
pub extend WalCheckpoint with @debug.Debug::{to_repr}
