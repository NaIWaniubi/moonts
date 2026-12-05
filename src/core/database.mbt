///|
pub(all) struct Database {
  config : DatabaseConfig
  mut series : @hashmap.HashMap[String, Series]
  mut last_timestamp_ms : @hashmap.HashMap[String, Int64]
}

///|
pub fn Database::new(config : DatabaseConfig) -> Database raise CoreError {
  if config.chunk_span_ms <= 0 || config.max_samples_per_chunk <= 0 {
    raise CoreError::InvalidConfig("chunk span and sample limit must be positive")
  }
  {
    config,
    series: @hashmap.HashMap([]),
    last_timestamp_ms: @hashmap.HashMap([]),
  }
}

///|
pub fn Database::default() -> Database {
  Database::new({ chunk_span_ms: 7_200_000L, max_samples_per_chunk: 120, retention_ms: 0L }) catch {
    _ => abort("invalid default database config")
  }
}

///|
fn finite(value : Double) -> Bool {
  let bits = value.reinterpret_as_uint64()
  (bits & 0x7FF0000000000000UL) != 0x7FF0000000000000UL
}

///|
fn partition_start(timestamp_ms : Int64, span_ms : Int64) -> Int64 {
  let mut quotient = timestamp_ms / span_ms
  if timestamp_ms < 0 && timestamp_ms % span_ms != 0 {
    quotient -= 1
  }
  if quotient < -9_223_372_036_854_775_808L / span_ms {
    -9_223_372_036_854_775_808L
  } else {
    quotient * span_ms
  }
}

///|
pub fn Database::append(
  self : Database,
  metric : String,
  labels : Labels,
  timestamp_ms : Int64,
  value : Double,
) -> Unit raise CoreError {
  let key = SeriesKey::new(metric, labels)
  if !finite(value) {
    raise CoreError::NonFiniteValue
  }
  let id = key.id()
  if self.last_timestamp_ms.get(id) is Some(last) {
    if timestamp_ms < last {
      raise CoreError::OutOfOrder(timestamp_ms, last)
    }
  }
  let sample = { timestamp_ms, value }
  match self.series.get(id) {
    Some(series) => {
      let last_index = series.chunks.length() - 1
      let chunk = series.chunks[last_index]
      if chunk.samples.length() < self.config.max_samples_per_chunk &&
        timestamp_ms - chunk.start_ms < self.config.chunk_span_ms {
        series.chunks[last_index].samples.push(sample)
      } else {
        series.chunks.push({
          start_ms: partition_start(timestamp_ms, self.config.chunk_span_ms),
          samples: [sample],
        })
      }
    }
    None => {
      self.series.set(id, {
        key,
        chunks: [{ start_ms: partition_start(timestamp_ms, self.config.chunk_span_ms), samples: [sample] }],
      })
    }
  }
  self.last_timestamp_ms.set(id, timestamp_ms)
  ()
}

///|
fn matches(labels : Labels, matchers : Array[(String, String)]) -> Bool {
  for (name, expected) in matchers {
    if labels.get(name) != Some(expected) {
      return false
    }
  }
  true
}

///|
pub fn Database::select(
  self : Database,
  metric : String,
  matchers : Array[(String, String)],
  start_ms : Int64,
  end_ms : Int64,
) -> Array[Series] {
  let out : Array[Series] = []
  for (_, series) in self.series.iter() {
    if series.key.metric != metric || !matches(series.key.labels, matchers) {
      continue
    }
    let chunks : Array[Chunk] = []
    for chunk in series.chunks {
      let samples : Array[Sample] = []
      for sample in chunk.samples {
        if sample.timestamp_ms >= start_ms && sample.timestamp_ms <= end_ms {
          samples.push(sample)
        }
      }
      if samples.length() > 0 {
        chunks.push({ start_ms: chunk.start_ms, samples })
      }
    }
    if chunks.length() > 0 {
      out.push({ key: series.key, chunks })
    }
  }
  out.sort_by(fn(a, b) { a.key.id().lexical_compare(b.key.id()) })
  out
}

///|
pub fn Database::query_range(
  self : Database,
  metric : String,
  matchers : Array[(String, String)],
  start_ms : Int64,
  end_ms : Int64,
  step_ms : Int64,
) -> Array[Series] {
  if step_ms <= 0 || start_ms > end_ms {
    return []
  }
  let selected = self.select(metric, matchers, start_ms, end_ms)
  let out : Array[Series] = []
  for series in selected {
    let all : Array[Sample] = []
    for chunk in series.chunks {
      all.append(chunk.samples)
    }
    if all.length() == 0 {
      continue
    }
    let samples : Array[Sample] = []
    let mut timestamp = start_ms
    let mut index = 0
    while timestamp <= end_ms {
      while index + 1 < all.length() && all[index + 1].timestamp_ms <= timestamp {
        index += 1
      }
      if all[index].timestamp_ms <= timestamp {
        samples.push({ timestamp_ms: timestamp, value: all[index].value })
      }
      if timestamp > 9_223_372_036_854_775_807L - step_ms {
        break
      }
      timestamp += step_ms
    }
    out.push({ key: series.key, chunks: [{ start_ms: start_ms, samples }] })
  }
  out
}

///|
pub fn Database::apply_retention(self : Database, now_ms : Int64) -> Int {
  if self.config.retention_ms <= 0 {
    return 0
  }
  if now_ms < -9_223_372_036_854_775_808L + self.config.retention_ms {
    return 0
  }
  let cutoff = now_ms - self.config.retention_ms
  let mut removed = 0
  let ids : Array[String] = []
  for (id, series) in self.series.iter() {
    let chunks : Array[Chunk] = []
    for chunk in series.chunks {
      let samples : Array[Sample] = []
      for sample in chunk.samples {
        if sample.timestamp_ms >= cutoff {
          samples.push(sample)
        } else {
          removed += 1
        }
      }
      if samples.length() > 0 {
        chunks.push({ start_ms: chunk.start_ms, samples })
      }
    }
    if chunks.length() == 0 {
      ids.push(id)
    } else {
      self.series.set(id, { key: series.key, chunks })
    }
  }
  for id in ids {
    self.series.remove(id)
    self.last_timestamp_ms.remove(id)
  }
  removed
}

///|
pub fn Database::downsample(self : Database, metric : String, bucket_ms : Int64) -> Int {
  if bucket_ms <= 0 {
    return 0
  }
  let mut buckets = 0
  for (id, series) in self.series.iter() {
    if series.key.metric != metric {
      continue
    }
    let grouped : @hashmap.HashMap[Int64, Array[Sample]] = @hashmap.HashMap([])
    for chunk in series.chunks {
      for sample in chunk.samples {
        let bucket = partition_start(sample.timestamp_ms, bucket_ms)
        let target = match grouped.get(bucket) {
          Some(samples) => samples
          None => {
            let samples : Array[Sample] = []
            grouped.set(bucket, samples)
            samples
          }
        }
        target.push(sample)
      }
    }
    let chunks : Array[Chunk] = []
    for (bucket, samples) in grouped.iter() {
      let mut mean = 0.0
      for i in 0..<samples.length() {
        let count = (i + 1).to_double()
        mean = mean * ((count - 1.0) / count) + samples[i].value / count
      }
      chunks.push({ start_ms: bucket, samples: [{ timestamp_ms: bucket, value: mean }] })
      buckets += 1
    }
    chunks.sort_by(fn(a, b) { a.start_ms.compare(b.start_ms) })
    self.series.set(id, { key: series.key, chunks })
  }
  buckets
}

///|
/// 返回所有已存储 series 的确定性深拷贝。该只读快照供 WASM 实验室
/// 计算 chunk 与压缩指标，不暴露可变数据库内部状态。
pub fn Database::all_series(self : Database) -> Array[Series] {
  let out : Array[Series] = []
  for (_, series) in self.series.iter() {
    let labels : Labels = {
      names: series.key.labels.names.copy(),
      values: series.key.labels.values.copy(),
    }
    let chunks : Array[Chunk] = []
    for chunk in series.chunks {
      let samples : Array[Sample] = []
      for sample in chunk.samples {
        samples.push({ timestamp_ms: sample.timestamp_ms, value: sample.value })
      }
      chunks.push({ start_ms: chunk.start_ms, samples })
    }
    out.push({ key: { metric: series.key.metric, labels }, chunks })
  }
  out.sort_by(fn(a, b) { a.key.id().lexical_compare(b.key.id()) })
  out
}

///|
pub fn Database::stats(self : Database) -> DbStats {
  let mut chunks = 0
  let mut samples = 0
  for (_, series) in self.series.iter() {
    chunks += series.chunks.length()
    for chunk in series.chunks {
      samples += chunk.samples.length()
    }
  }
  { series_count: self.series.length(), chunk_count: chunks, sample_count: samples }
}
