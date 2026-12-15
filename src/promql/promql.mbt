///|
/// A deliberately small PromQL subset with deterministic, testable semantics.
pub(all) enum WindowAggKind {
  SumOverTime
  AvgOverTime
  MinOverTime
  MaxOverTime
}

///|
pub(all) enum Expr {
  Selector(String, @core.Labels, Int64?)
  Rate(Expr, Int64)
  SumBy(Array[String], Expr)
  TopK(Int, Expr)
  WindowAgg(WindowAggKind, Expr, Int64)
}

///|
pub(all) suberror ParseError {
  Parse(Int, String)
} derive(Eq, Debug)

///|
pub(all) suberror EvalError {
  MissingRange
  NotEnoughSamples
  ZeroInterval
  InvalidExpression(String)
} derive(Eq, Debug)

///|
pub impl Show for ParseError with fn output(self : ParseError, logger : &Logger) -> Unit {
  match self {
    ParseError::Parse(offset, message) => {
      logger.write_string("parse error at ")
      logger.write_string(offset.to_string())
      logger.write_string(": ")
      logger.write_string(message)
    }
  }
}

///|
pub impl Show for EvalError with fn output(self : EvalError, logger : &Logger) -> Unit {
  match self {
    MissingRange => logger.write_string("range selector required")
    NotEnoughSamples => logger.write_string("at least two samples required")
    ZeroInterval => logger.write_string("sample interval must be positive")
    InvalidExpression(message) => {
      logger.write_string("invalid expression: ")
      logger.write_string(message)
    }
  }
}

///|
priv struct Parser {
  input : String
  chars : Array[Char]
  mut pos : Int
}

///|
fn Parser::new(input : String) -> Parser {
  { input, chars: input.to_array(), pos: 0 }
}

///|
fn Parser::peek(self : Parser) -> Char? {
  self.chars.get(self.pos)
}

///|
fn Parser::skip_ws(self : Parser) -> Unit {
  while self.peek() is Some(c) && (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
    self.pos += 1
  }
}

///|
fn Parser::consume(self : Parser, expected : Char) -> Unit raise ParseError {
  self.skip_ws()
  if self.peek() != Some(expected) {
    raise ParseError::Parse(self.pos, "expected '" + expected.to_string() + "'")
  }
  self.pos += 1
}

///|
fn Parser::identifier(self : Parser) -> String raise ParseError {
  self.skip_ws()
  let start = self.pos
  if self.peek() is Some(c) && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == ':') {
    self.pos += 1
  } else {
    raise ParseError::Parse(self.pos, "expected identifier")
  }
  while self.peek() is Some(c) && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == ':') {
    self.pos += 1
  }
  self.input[start:self.pos].to_owned()
}

///|
fn Parser::string(self : Parser) -> String raise ParseError {
  self.consume('"')
  let out = StringBuilder::StringBuilder()
  while true {
    let c = match self.peek() {
      Some(value) => value
      None => raise ParseError::Parse(self.pos, "unterminated string")
    }
    self.pos += 1
    match c {
      '"' => return out.to_string()
      '\\' => {
        let escaped = match self.peek() {
          Some(value) => value
          None => raise ParseError::Parse(self.pos, "unterminated escape")
        }
        self.pos += 1
        match escaped {
          'n' => out.write_char('\n')
          'r' => out.write_char('\r')
          't' => out.write_char('\t')
          '\\' => out.write_char('\\')
          '"' => out.write_char('"')
          _ => raise ParseError::Parse(self.pos - 1, "invalid escape")
        }
      }
      _ => out.write_char(c)
    }
  }
  raise ParseError::Parse(self.pos, "unterminated string")
}

///|
fn Parser::labels(self : Parser) -> @core.Labels raise ParseError {
  self.skip_ws()
  if self.peek() != Some('{') {
    return @core.Labels::new([]) catch { _ => raise ParseError::Parse(self.pos, "invalid empty labels") }
  }
  self.pos += 1
  let pairs : Array[(String, String)] = []
  self.skip_ws()
  if self.peek() == Some('}') {
    self.pos += 1
    return @core.Labels::new(pairs) catch { _ => raise ParseError::Parse(self.pos, "invalid labels") }
  }
  while true {
    let name = self.identifier()
    self.skip_ws()
    if self.peek() != Some('=') {
      raise ParseError::Parse(self.pos, "only exact label matchers are supported")
    }
    self.pos += 1
    let value = self.string()
    pairs.push((name, value))
    self.skip_ws()
    match self.peek() {
      Some(',') => self.pos += 1
      Some('}') => {
        self.pos += 1
        break
      }
      _ => raise ParseError::Parse(self.pos, "expected ',' or '}'")
    }
  }
  @core.Labels::new(pairs) catch { error =>
    raise ParseError::Parse(self.pos, error.to_string())
  }
}

///|
fn Parser::duration(self : Parser) -> Int64 raise ParseError {
  self.skip_ws()
  let start = self.pos
  let mut value = 0L
  while self.peek() is Some(c) && c >= '0' && c <= '9' {
    value = value * 10L + (c.to_int() - '0'.to_int()).to_int64()
    self.pos += 1
  }
  if self.pos == start {
    raise ParseError::Parse(self.pos, "expected duration")
  }
  let unit = self.identifier()
  let multiplier = match unit {
    "ms" => 1L
    "s" => 1000L
    "m" => 60000L
    "h" => 3600000L
    "d" => 86400000L
    "w" => 604800000L
    "y" => 31536000000L
    _ => raise ParseError::Parse(start, "unknown duration unit: " + unit)
  }
  if value <= 0 {
    raise ParseError::Parse(start, "duration must be positive")
  }
  value * multiplier
}

///|
fn Parser::range(self : Parser) -> Int64 raise ParseError {
  self.consume('[')
  let value = self.duration()
  self.consume(']')
  value
}

///|
fn Parser::label_list(self : Parser) -> Array[String] raise ParseError {
  self.consume('(')
  let names : Array[String] = []
  self.skip_ws()
  if self.peek() == Some(')') {
    self.pos += 1
    return names
  }
  while true {
    names.push(self.identifier())
    self.skip_ws()
    match self.peek() {
      Some(',') => self.pos += 1
      Some(')') => {
        self.pos += 1
        return names
      }
      _ => raise ParseError::Parse(self.pos, "expected ',' or ')'")
    }
  }
  raise ParseError::Parse(self.pos, "unterminated label list")
}

///|
fn Parser::integer(self : Parser) -> Int raise ParseError {
  self.skip_ws()
  let start = self.pos
  let mut value = 0
  while self.peek() is Some(c) && c >= '0' && c <= '9' {
    value = value * 10 + (c.to_int() - '0'.to_int())
    self.pos += 1
  }
  if self.pos == start {
    raise ParseError::Parse(self.pos, "expected integer")
  }
  value
}

///|
fn Parser::expression(self : Parser) -> Expr raise ParseError {
  self.skip_ws()
  if self.peek() == Some('(') {
    self.pos += 1
    let inner = self.expression()
    self.consume(')')
    return inner
  }
  let name = self.identifier()
  self.skip_ws()
  if name == "sum" {
    let by = self.identifier()
    if by != "by" {
      raise ParseError::Parse(self.pos, "sum requires 'by'")
    }
    let labels = self.label_list()
    let inner = self.expression()
    return SumBy(labels, inner)
  }
  if self.peek() == Some('(') {
    self.pos += 1
    if name == "topk" {
      let count = self.integer()
      self.consume(',')
      let inner = self.expression()
      self.consume(')')
      return TopK(count, inner)
    }
    let inner = self.expression()
    self.consume(')')
    let range = match inner {
      Selector(_, _, Some(value)) => value
      _ => raise ParseError::Parse(self.pos, name + " requires a range selector")
    }
    return match name {
      "rate" => Rate(inner, range)
      "sum_over_time" => WindowAgg(SumOverTime, inner, range)
      "avg_over_time" => WindowAgg(AvgOverTime, inner, range)
      "min_over_time" => WindowAgg(MinOverTime, inner, range)
      "max_over_time" => WindowAgg(MaxOverTime, inner, range)
      _ => raise ParseError::Parse(self.pos, "unsupported function: " + name)
    }
  }
  let metric = if name == "__name__" { "" } else { name }
  let labels = self.labels()
  let range = if self.peek() == Some('[') { Some(self.range()) } else { None }
  Selector(metric, labels, range)
}

///|
pub fn parse(input : String) -> Expr raise ParseError {
  let parser = Parser::new(input)
  let expr = parser.expression()
  parser.skip_ws()
  if parser.pos != parser.chars.length() {
    raise ParseError::Parse(parser.pos, "unexpected trailing input")
  }
  expr
}

///|
fn matchers(labels : @core.Labels) -> Array[(String, String)] {
  let pairs : Array[(String, String)] = []
  for i in 0..<labels.names.length() {
    pairs.push((labels.names[i], labels.values[i]))
  }
  pairs
}

///|
fn samples(series : @core.Series) -> Array[@core.Sample] {
  let out : Array[@core.Sample] = []
  for chunk in series.chunks {
    out.append(chunk.samples)
  }
  out
}

///|
fn result_series(labels : @core.Labels, eval_ms : Int64, value : Double) -> @core.Series {
  {
    key: { metric: "", labels },
    chunks: [{ start_ms: eval_ms, samples: [{ timestamp_ms: eval_ms, value }] }],
  }
}

///|
fn sort_series(series : Array[@core.Series]) -> Array[@core.Series] {
  series.sort_by(fn(a, b) { a.key.id().lexical_compare(b.key.id()) })
  series
}

///|
fn eval_rate_series(series : @core.Series, range_ms : Int64, eval_ms : Int64) -> @core.Series raise EvalError {
  let points = samples(series)
  if points.length() < 2 {
    raise EvalError::NotEnoughSamples
  }
  let first = points[0]
  let last = points[points.length() - 1]
  let sampled_interval = last.timestamp_ms - first.timestamp_ms
  if sampled_interval <= 0 {
    raise EvalError::ZeroInterval
  }
  let range_start = eval_ms - range_ms
  // Counter-reset correction (Prometheus extrapolatedRate): a decrease between
  // consecutive samples means the counter was reset, so credit back the value
  // held just before each reset instead of subtracting the drop from the delta.
  let mut result_delta = last.value - first.value
  for i in 1..<points.length() {
    if points[i].value < points[i - 1].value {
      result_delta += points[i - 1].value
    }
  }
  // Boundary extrapolation and rate conversion, following Prometheus
  // extrapolatedRate exactly (promql/functions.go), all durations in seconds:
  //   factor = (sampled + durationToStart + durationToEnd) / sampled
  //   if isRate: factor /= range_seconds
  //   value = resultDelta * factor
  // The previous code multiplied by extrapolated/sampled but divided by the
  // SAMPLED interval instead of the RANGE, which inflated every rate.
  let sampled_seconds = sampled_interval.to_double() / 1000.0
  let range_seconds = range_ms.to_double() / 1000.0
  let average_interval = sampled_seconds / (points.length() - 1).to_int64().to_double()
  let threshold = average_interval * 11.0 / 10.0
  let mut duration_to_start = (first.timestamp_ms - range_start).to_double() / 1000.0
  if duration_to_start >= threshold {
    duration_to_start = average_interval / 2.0
  }
  // Counters cannot be negative: never extrapolate before the counter's zero
  // point (Prometheus extrapolatedRate zero-point adjustment).
  if result_delta > 0.0 && first.value >= 0.0 {
    let duration_to_zero = sampled_seconds * (first.value / result_delta)
    if duration_to_zero < duration_to_start {
      duration_to_start = duration_to_zero
    }
  }
  let mut duration_to_end = (eval_ms - last.timestamp_ms).to_double() / 1000.0
  if duration_to_end >= threshold {
    duration_to_end = average_interval / 2.0
  }
  let factor = (sampled_seconds + duration_to_start + duration_to_end) / sampled_seconds / range_seconds
  let value = result_delta * factor
  result_series(series.key.labels, eval_ms, value)
}

///|
fn eval_window_series(
  series : @core.Series,
  kind : WindowAggKind,
  eval_ms : Int64,
) -> @core.Series raise EvalError {
  let points = samples(series)
  if points.length() == 0 {
    raise EvalError::NotEnoughSamples
  }
  let value = match kind {
    SumOverTime => {
      let mut total = 0.0
      for point in points {
        total += point.value
      }
      total
    }
    AvgOverTime => {
      let mut total = 0.0
      for point in points {
        total += point.value
      }
      total / points.length().to_double()
    }
    MinOverTime => {
      let mut minimum = points[0].value
      for point in points {
        if point.value < minimum {
          minimum = point.value
        }
      }
      minimum
    }
    MaxOverTime => {
      let mut maximum = points[0].value
      for point in points {
        if point.value > maximum {
          maximum = point.value
        }
      }
      maximum
    }
  }
  result_series(series.key.labels, eval_ms, value)
}

///|
pub fn eval(db : @core.Database, expr : Expr, eval_ms : Int64) -> Array[@core.Series] raise EvalError {
  match expr {
    Selector(metric, labels, range) => {
      let (start_ms, end_ms) = match range {
        Some(value) => (eval_ms - value + 1, eval_ms)
        None => (eval_ms, eval_ms)
      }
      db.select(metric, matchers(labels), start_ms, end_ms)
    }
    Rate(inner, range) => {
      let selected = match inner {
        Selector(metric, labels, _) => db.select(metric, matchers(labels), eval_ms - range + 1, eval_ms)
        _ => raise EvalError::InvalidExpression("rate expects a selector")
      }
      let out = selected.map((series) => eval_rate_series(series, range, eval_ms))
      sort_series(out)
    }
    WindowAgg(kind, inner, range) => {
      let selected = match inner {
        Selector(metric, labels, _) => db.select(metric, matchers(labels), eval_ms - range + 1, eval_ms)
        _ => raise EvalError::InvalidExpression("window function expects a selector")
      }
      let out = selected.map((series) => eval_window_series(series, kind, eval_ms))
      sort_series(out)
    }
    SumBy(group_labels, inner) => {
      let selected = eval(db, inner, eval_ms)
      let groups : @hashmap.HashMap[String, (@core.Labels, Double)] = @hashmap.HashMap([])
      for series in selected {
        let points = samples(series)
        if points.length() == 0 {
          continue
        }
        let pairs : Array[(String, String)] = []
        for name in group_labels {
          match series.key.labels.get(name) {
            Some(value) => pairs.push((name, value))
            None => ()
          }
        }
        let labels = @core.Labels::new(pairs) catch { _ => raise EvalError::InvalidExpression("invalid grouping labels") }
        let id = labels.to_canonical()
        let previous = match groups.get(id) {
          Some((_, value)) => value
          None => 0.0
        }
        groups.set(id, (labels, previous + points[points.length() - 1].value))
      }
      let out = groups.to_array().map(fn(entry) { result_series(entry.1.0, eval_ms, entry.1.1) })
      sort_series(out)
    }
    TopK(count, inner) => {
      let selected = eval(db, inner, eval_ms)
      selected.sort_by(fn(a, b) {
        let av = samples(a)[samples(a).length() - 1].value
        let bv = samples(b)[samples(b).length() - 1].value
        if av == bv { a.key.id().lexical_compare(b.key.id()) } else { bv.compare(av) }
      })
      if selected.length() > count {
        selected[0:count].to_owned()
      } else {
        selected
      }
    }
  }
}

pub extend ParseError with Eq::{equal, not_equal}
pub extend ParseError with @debug.Debug::{to_repr}
pub extend ParseError with Show::{to_string, output}
pub extend EvalError with Eq::{equal, not_equal}
pub extend EvalError with @debug.Debug::{to_repr}
pub extend EvalError with Show::{to_string, output}
