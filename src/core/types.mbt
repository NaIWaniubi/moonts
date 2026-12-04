///|
/// Core data model for MoonTS. This package has no filesystem dependency.
pub(all) struct Sample {
  timestamp_ms : Int64
  value : Double
} derive(Eq, Debug)

///|
pub(all) struct Labels {
  names : Array[String]
  values : Array[String]
} derive(Eq, Debug)

///|
pub(all) struct SeriesKey {
  metric : String
  labels : Labels
} derive(Eq, Debug)

///|
pub(all) struct Chunk {
  start_ms : Int64
  samples : Array[Sample]
} derive(Eq, Debug)

///|
pub(all) struct Series {
  key : SeriesKey
  chunks : Array[Chunk]
} derive(Eq, Debug)

///|
pub(all) struct DatabaseConfig {
  chunk_span_ms : Int64
  max_samples_per_chunk : Int
  retention_ms : Int64
} derive(Eq, Debug)

///|
pub(all) struct DbStats {
  series_count : Int
  chunk_count : Int
  sample_count : Int
} derive(Eq, Debug)

///|
pub(all) suberror CoreError {
  EmptyMetric
  InvalidLabel(String)
  DuplicateLabel(String)
  OutOfOrder(Int64, Int64)
  NonFiniteValue
  InvalidConfig(String)
} derive(Eq, Debug)

///|
pub impl Show for CoreError with fn output(self : CoreError, logger : &Logger) -> Unit {
  match self {
    EmptyMetric => logger.write_string("metric name must not be empty")
    InvalidLabel(name) => {
      logger.write_string("invalid label name: ")
      logger.write_string(name)
    }
    DuplicateLabel(name) => {
      logger.write_string("duplicate label name: ")
      logger.write_string(name)
    }
    OutOfOrder(got, last) => {
      logger.write_string("out-of-order timestamp ")
      logger.write_string(got.to_string())
      logger.write_string(" after ")
      logger.write_string(last.to_string())
    }
    NonFiniteValue => logger.write_string("NaN and infinity are not supported")
    InvalidConfig(message) => {
      logger.write_string("invalid database config: ")
      logger.write_string(message)
    }
  }
}

///|
fn valid_label_name(name : String) -> Bool {
  let chars = name.to_array()
  if chars.length() == 0 {
    return false
  }
  let first = chars[0].to_int()
  if !((first >= 65 && first <= 90) || (first >= 97 && first <= 122) || first == 95) {
    return false
  }
  for i in 1..<chars.length() {
    let c = chars[i].to_int()
    if !((c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95) {
      return false
    }
  }
  true
}

///|
/// Build a canonical label set. Input order is irrelevant; duplicate names
/// are rejected instead of being silently overwritten.
pub fn Labels::new(pairs : Array[(String, String)]) -> Labels raise CoreError {
  let sorted = pairs.copy()
  sorted.sort_by(fn(a, b) { a.0.lexical_compare(b.0) })
  let names : Array[String] = []
  let values : Array[String] = []
  for i in 0..<sorted.length() {
    let (name, value) = sorted[i]
    if !valid_label_name(name) {
      raise CoreError::InvalidLabel(name)
    }
    if i > 0 && sorted[i - 1].0 == name {
      raise CoreError::DuplicateLabel(name)
    }
    names.push(name)
    values.push(value)
  }
  { names, values }
}

///|
pub fn Labels::get(self : Labels, name : String) -> String? {
  for i in 0..<self.names.length() {
    if self.names[i] == name {
      return Some(self.values[i])
    }
  }
  None
}

///|
pub fn Labels::to_canonical(self : Labels) -> String {
  let out = StringBuilder::StringBuilder()
  for i in 0..<self.names.length() {
    if i > 0 {
      out.write_char(',')
    }
    out.write_string(self.names[i].length().to_string())
    out.write_char(':')
    out.write_string(self.names[i])
    out.write_char('=')
    out.write_string(self.values[i].length().to_string())
    out.write_char(':')
    out.write_string(self.values[i])
  }
  out.to_string()
}

///|
pub fn SeriesKey::new(metric : String, labels : Labels) -> SeriesKey raise CoreError {
  if metric.length() == 0 {
    raise CoreError::EmptyMetric
  }
  { metric, labels }
}

///|
pub fn SeriesKey::id(self : SeriesKey) -> String {
  self.metric.length().to_string() + ":" + self.metric + "{" + self.labels.to_canonical() + "}"
}

pub extend Sample with Eq::{equal, not_equal}
pub extend Sample with @debug.Debug::{to_repr}
pub extend Labels with Eq::{equal, not_equal}
pub extend Labels with @debug.Debug::{to_repr}
pub extend SeriesKey with Eq::{equal, not_equal}
pub extend SeriesKey with @debug.Debug::{to_repr}
pub extend Chunk with Eq::{equal, not_equal}
pub extend Chunk with @debug.Debug::{to_repr}
pub extend Series with Eq::{equal, not_equal}
pub extend Series with @debug.Debug::{to_repr}
pub extend DatabaseConfig with Eq::{equal, not_equal}
pub extend DatabaseConfig with @debug.Debug::{to_repr}
pub extend DbStats with Eq::{equal, not_equal}
pub extend DbStats with @debug.Debug::{to_repr}
pub extend CoreError with Eq::{equal, not_equal}
pub extend CoreError with @debug.Debug::{to_repr}
pub extend CoreError with Show::{to_string, output}
