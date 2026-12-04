///|
/// WASM 入口。浏览器宿主提供 argv 并捕获 stdout。
fn emit_series(series : Array[@core.Series]) -> Unit {
  let fields : Map[String, Json] = Map([])
  fields["series"] = Json::array(series.map(series_json))
  println(Json::object(fields).stringify(indent=2))
}

///|
fn run_v2(args : Array[String]) -> Unit {
  let result = run(args) catch { error =>
    {
      let fields : Map[String, Json] = Map([])
      fields["protocol"] = Json::string("moonts-web-v2")
      fields["error"] = Json::string(error.to_string())
      println(Json::object(fields).stringify(indent=2))
      return
    }
  }
  println(result.stringify(indent=2))
}

///|
fn demo(points : Int) -> Unit {
  let db = @core.Database::default()
  let labels = @core.Labels::new([("host", "web"), ("job", "demo")]) catch { _ =>
    { names: [], values: [] }
  }
  let mut index = 0
  while index < points {
    let wave = @math.sin(index.to_double() / 8.0) * 10.0
    db.append("requests", labels, index.to_int64() * 1000L, 50.0 + wave + (index % 7).to_double()) catch { _ =>
      ()
    }
    index += 1
  }
  let selected = db.select("requests", [("host", "web")], 0L, points.to_int64() * 1000L)
  emit_series(selected)
}

///|
fn main {
  let args = @env.args()
  if args.length() < 2 {
    println("{\"error\":\"missing command\"}")
    return
  }
  match args[1] {
    "demo" => {
      let points = if args.length() >= 3 {
        @string.parse_int64(args[2]) catch { _ => 120L }
      } else {
        120L
      }
      demo(points.to_int().max(1).min(10000))
    }
    "stats" => {
      let db = @core.Database::default()
      let fields : Map[String, Json] = Map([])
      fields["series"] = @json.to_json(db.stats().series_count)
      fields["samples"] = @json.to_json(db.stats().sample_count)
      println(Json::object(fields).stringify())
    }
    "write" => run_v2(args)
    "query" => run_v2(args)
    "fault" => run_v2(args)
    "recover" => run_v2(args)
    _ => println("{\"error\":\"unknown command\"}")
  }
}
