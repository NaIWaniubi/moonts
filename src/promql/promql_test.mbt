test "parser accepts selectors labels and durations" {
  let expr = @promql.parse("rate(http_requests_total{job=\"api\",code=\"200\"}[5m])")
  match expr {
    @promql.Expr::Rate(_, range) => assert_eq(range, 300000L)
    _ => fail("expected rate expression")
  }
}

test "parser accepts sum by and topk" {
  let _ = @promql.parse("sum by (job) (rate(cpu[1m]))")
  let _ = @promql.parse("topk(3, sum by (job) (rate(cpu[1m])))")
}

test "parser rejects malformed input with an offset" {
  let _ = @promql.parse("rate(cpu[)") catch { error =>
    {
      match error {
        @promql.ParseError::Parse(offset, message) => {
          assert_true(offset >= 0)
          assert_true(message.length() > 0)
        }
      }
      return ()
    }
  }
  fail("malformed expression accepted")
}

test "rate matches hand calculated extrapolation" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([("job", "api")])
  db.append("cpu", labels, 2000L, 10.0)
  db.append("cpu", labels, 6000L, 30.0)
  let expr = @promql.parse("rate(cpu[10s])")
  let result = @promql.eval(db, expr, 10000L)
  assert_eq(result.length(), 1)
  // sampled=4000ms, avg=4000, threshold=4400, dur_start=2000(<4400 -> +2000),
  // dur_end=4000(<4400 -> +4000) -> extrapolated=10000, factor=2.5,
  // delta=30-10=20, raw=20/(4000/1000)=5, value=5*2.5=12.5.
  assert_eq(result[0].chunks[0].samples[0].value, 12.5)
  // eval 11000: range_start=1000, dur_start=1000(<4400 -> +1000),
  // dur_end=5000(>=4400 -> +avg/2=2000) -> extrapolated=7000, factor=1.75,
  // raw=5, value=5*1.75=8.75.
  let extrapolated = @promql.eval(db, expr, 11000L)
  assert_eq(extrapolated[0].chunks[0].samples[0].value, 8.75)
}

test "sum by groups labels and sums values" {
  let db = @core.Database::default()
  let a = @core.Labels::new([("job", "api"), ("host", "a")])
  let b = @core.Labels::new([("job", "api"), ("host", "b")])
  let c = @core.Labels::new([("job", "worker"), ("host", "c")])
  for (labels, delta) in [(a, 10.0), (b, 14.0), (c, 100.0)] {
    db.append("cpu", labels, 2000L, 0.0)
    db.append("cpu", labels, 6000L, delta)
  }
  let expr = @promql.parse("sum by (job) (rate(cpu[10s]))")
  let result = @promql.eval(db, expr, 10000L)
  assert_eq(result.length(), 2)
  let mut api : @core.Series? = None
  for series in result {
    if series.key.labels.get("job") == Some("api") {
      api = Some(series)
    }
  }
  let api = api.unwrap()
  // Per-series rate at eval 10000 (factor=2.5 as in the rate test):
  //   a: (10-0)/(4000/1000)*2.5 = 2.5*2.5 = 6.25
  //   b: (14-0)/(4000/1000)*2.5 = 3.5*2.5 = 8.75
  //   sum by (job)="api" = 6.25 + 8.75 = 15.0
  assert_eq(api.chunks[0].samples[0].value, 15.0)
}

test "topk orders by value and keeps the largest" {
  let db = @core.Database::default()
  for (host, value) in [("a", 1.0), ("b", 3.0), ("c", 2.0)] {
    let labels = @core.Labels::new([("host", host)])
    db.append("cpu", labels, 1000L, value)
  }
  let expr = @promql.parse("topk(2, cpu)")
  let result = @promql.eval(db, expr, 1000L)
  assert_eq(result.length(), 2)
  assert_eq(result[0].chunks[0].samples[0].value, 3.0)
  assert_eq(result[1].chunks[0].samples[0].value, 2.0)
}

test "window aggregation computes average over the range" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([])
  db.append("cpu", labels, 1000L, 2.0)
  db.append("cpu", labels, 2000L, 4.0)
  db.append("cpu", labels, 3000L, 6.0)
  let expr = @promql.parse("avg_over_time(cpu[5s])")
  let result = @promql.eval(db, expr, 5000L)
  assert_eq(result[0].chunks[0].samples[0].value, 4.0)
}

test "rate corrects for counter resets to a positive value" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([("job", "api")])
  // Window query lower bound is eval_ms - range_ms + 1, so eval 3000 / range 4s
  // gives [1, 3000] and all three samples are retained (a t=0 sample is dropped).
  db.append("cpu", labels, 1000L, 10.0)
  db.append("cpu", labels, 2000L, 5.0)
  db.append("cpu", labels, 3000L, 3.0)
  let expr = @promql.parse("rate(cpu[4s])")
  let result = @promql.eval(db, expr, 3000L)
  assert_eq(result.length(), 1)
  // Counter-reset correction: delta = last - first = 3 - 10 = -7.
  //   i=1: 5 < 10 (reset) -> result_delta += points[0].value(10) = 3
  //   i=2: 3 < 5  (reset) -> result_delta += points[1].value(5)  = 8
  // sampled = 3000-1000 = 2000ms -> raw = 8 / (2000/1000) = 8/2 = 4.
  // Extrapolation: avg = 2000/2 = 1000, threshold = 1100;
  //   range_start = 3000-4000 = -1000, dur_start = 1000-(-1000) = 2000 (>=1100 -> +avg/2 = 500),
  //   dur_end = 3000-3000 = 0 (<1100 -> +0) -> extrapolated = 2500 -> factor = 2500/2000 = 1.25.
  //   value = 4 * 1.25 = 5.0.
  // The resets are now counted positive (5.0 > 0); the old code yielded -7.0.
  assert_eq(result[0].chunks[0].samples[0].value, 5.0)
}

test "rate boundary extrapolation exceeds naive slope on ordinary input" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([("job", "api")])
  db.append("cpu", labels, 2000L, 10.0)
  db.append("cpu", labels, 6000L, 30.0)
  let expr = @promql.parse("rate(cpu[10s])")
  let result = @promql.eval(db, expr, 10000L)
  let value = result[0].chunks[0].samples[0].value
  // Naive (no extrapolation) slope = delta / interval = (30-10)/((6000-2000)/1000)
  //   = 20/4 = 5.0.
  let naive = 5.0
  // Boundary extrapolation fires: sampled=4000, dur_start=2000(<4400 -> +2000),
  //   dur_end=4000(<4400 -> +4000) -> extrapolated=10000, factor=10000/4000=2.5.
  //   value = 5.0 * 2.5 = 12.5, so factor>1 and value strictly exceeds the naive
  //   slope — proving extrapolation fires on ordinary (non-edge) input.
  assert_eq(value, 12.5)
  assert_true(value > naive)
}
