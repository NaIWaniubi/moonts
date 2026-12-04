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
  assert_eq(result[0].chunks[0].samples[0].value, 5.0)
  let extrapolated = @promql.eval(db, expr, 11000L)
  assert_eq(extrapolated[0].chunks[0].samples[0].value, 11.25)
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
  assert_eq(api.chunks[0].samples[0].value, 6.0)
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
