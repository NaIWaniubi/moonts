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
  // Prometheus extrapolatedRate:
  // eval 10000: range [0,10s]; sampled=4s avg=4s threshold=4.4s;
  //   dur_start=2s(<4.4 -> +2), dur_end=4s(<4.4 -> +4);
  //   factor=(4+2+4)/4/10=0.25; delta=20 -> value=20*0.25=5.0.
  assert_eq(result[0].chunks[0].samples[0].value, 5.0)
  // eval 11000: range [1s,11s]; dur_start=1s(<4.4 -> +1);
  //   dur_end=5s(>=4.4 -> avg/2=2s);
  //   factor=(4+1+2)/4/10=0.175; value=20*0.175=3.5.
  let extrapolated = @promql.eval(db, expr, 11000L)
  assert_eq(extrapolated[0].chunks[0].samples[0].value, 3.5)
}

test "sum by groups labels and sums values" {
  let db = @core.Database::default()
  let a = @core.Labels::new([("job", "api"), ("host", "a")])
  let b = @core.Labels::new([("job", "api"), ("host", "b")])
  let c = @core.Labels::new([("job", "worker"), ("host", "c")])
  for (labels, delta) in [(a, 10.0), (b, 14.0), (c, 100.0)] {
    db.append("cpu", labels, 2000L, 5.0)
    db.append("cpu", labels, 6000L, 5.0 + delta)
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
  // Per-series rate at eval 10000 with Prometheus extrapolatedRate:
  //   a: first=5, delta=10 -> zero-point 4*(5/10)=2s (not < dur_start 2s);
  //      dur_start=2s(+2), dur_end=4s(+4); factor=(4+2+4)/4/10=0.25 -> 2.5
  //   b: first=5, delta=14 -> zero-point 4*(5/14)=1.4286s (<2s -> dur_start);
  //      factor=(4+1.4286+4)/4/10=0.23571 -> 14*0.23571=3.3
  //   sum by (job)="api" = 2.5 + 3.3 = 5.8
  assert_eq(api.chunks[0].samples[0].value, 5.8)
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
  // Prometheus extrapolatedRate with range [eval-4s, eval] = [-1s, 3s]:
  //   sampled = 2s, avg = 1s, threshold = 1.1s;
  //   dur_start = 2s (>=1.1 -> avg/2 = 0.5s); zero-point = 2s*(10/8)=2.5s (>0.5, keep 0.5);
  //   dur_end = 0; factor = (2 + 0.5 + 0)/2/4 = 0.3125;
  //   value = 8 * 0.3125 = 2.5.
  // The resets are now counted positive (2.5 > 0); the old code yielded a negative value.
  assert_eq(result[0].chunks[0].samples[0].value, 2.5)
}

test "rate boundary extrapolation fills gaps on ordinary input" {
  let db = @core.Database::default()
  let labels = @core.Labels::new([("job", "api")])
  db.append("cpu", labels, 2000L, 10.0)
  db.append("cpu", labels, 6000L, 30.0)
  let expr = @promql.parse("rate(cpu[10s])")
  let result = @promql.eval(db, expr, 10000L)
  let value = result[0].chunks[0].samples[0].value
  // No-extrapolation value over the whole range = delta / range_seconds = 20/10 = 2.0.
  let no_extrapolation = 2.0
  // Prometheus value = 20 * (4+2+4)/4/10 = 5.0: both edges are within threshold,
  // so the sampled delta is extrapolated to the full range. 5.0 > 2.0 proves the
  // boundary extrapolation is active on ordinary (non-edge) input.
  assert_eq(value, 5.0)
  assert_true(value > no_extrapolation)
}
