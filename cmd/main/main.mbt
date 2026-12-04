///|
/// Native CLI for MoonTS. Filesystem access is intentionally isolated here.
fn fail_json(message : String) -> Unit {
  let fields : Map[String, Json] = Map([])
  fields["error"] = Json::string(message)
  println(Json::object(fields).stringify(indent=2))
  @sys.exit(2)
}

///|
fn usage() -> String {
  "usage: moonts insert --db DIR metric timestamp_ms value [key=value ...]\n" +
  "       moonts ingest --db DIR --points N\n" +
  "       moonts query --db DIR metric [key=value ...] --start MS --end MS\n" +
  "       moonts promql --db DIR EXPR --eval MS\n" +
  "       moonts stats --db DIR\n" +
  "       moonts recover --db DIR\n" +
  "       moonts bench --points N"
}

///|
fn option_value(args : Array[String], name : String) -> String? {
  for i in 0..<args.length() {
    if args[i] == name && i + 1 < args.length() {
      return Some(args[i + 1])
    }
  }
  None
}

fn required_option(args : Array[String], name : String, message : String) -> String {
  match option_value(args, name) {
    Some(value) => value
    None => {
      fail_json(message)
      ""
    }
  }
}

///|
fn parse_labels(values : Array[String]) -> @core.Labels {
  let pairs : Array[(String, String)] = []
  for value in values {
    match value.split_once("=") {
      Some((name, label_value)) => pairs.push((name.to_owned(), label_value.to_owned()))
      None => {
        fail_json("invalid label (expected key=value): " + value)
        ()
      }
    }
  }
  @core.Labels::new(pairs) catch { error =>
    {
      fail_json(error.to_string())
      { names: [], values: [] }
    }
  }
}

fn matchers_of(labels : @core.Labels) -> Array[(String, String)] {
  let pairs : Array[(String, String)] = []
  for i in 0..<labels.names.length() {
    pairs.push((labels.names[i], labels.values[i]))
  }
  pairs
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
fn all_samples(series : @core.Series) -> Array[@core.Sample] {
  let samples : Array[@core.Sample] = []
  for chunk in series.chunks {
    samples.append(chunk.samples)
  }
  samples
}

///|
fn series_json(series : @core.Series) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["metric"] = Json::string(series.key.metric)
  fields["labels"] = labels_json(series.key.labels)
  fields["samples"] = Json::array(all_samples(series).map(fn(sample) {
    let point : Map[String, Json] = Map([])
    point["timestamp_ms"] = @json.to_json(sample.timestamp_ms)
    point["value"] = @json.to_json(sample.value)
    Json::object(point)
  }))
  Json::object(fields)
}

///|
fn stats_json(stats : @core.DbStats) -> Json {
  let fields : Map[String, Json] = Map([])
  fields["series"] = @json.to_json(stats.series_count)
  fields["chunks"] = @json.to_json(stats.chunk_count)
  fields["samples"] = @json.to_json(stats.sample_count)
  Json::object(fields)
}

///|
struct LoadedDatabase {
  db : @core.Database
  recovery : @codec.WalRecovery
  reset_checkpoint : Bool
}

///|
async fn load_db(dir : String) -> LoadedDatabase {
  let snapshot = "\{dir}/snapshot.mts"
  let wal = "\{dir}/wal.mtw"
  let (db, wal_checkpoint) = if @fs.exists(snapshot) {
    let decoded = @codec.decode_database_with_checkpoint((@fs.read_file(snapshot)).binary()) catch { error =>
      {
        fail_json("cannot decode snapshot: " + error.to_string())
        { database: @core.Database::default(), wal_checkpoint: None }
      }
    }
    (decoded.database, decoded.wal_checkpoint)
  } else {
    (@core.Database::default(), None)
  }
  if !@fs.exists(wal) {
    let reset_checkpoint = match wal_checkpoint {
      Some(checkpoint) => checkpoint.offset_bytes > 0UL
      None => false
    }
    return {
      db,
      recovery: { entries: [], consumed_bytes: 0, stopped_reason: None, checkpoint_error: false },
      reset_checkpoint,
    }
  }
  let wal_data = (@fs.read_file(wal)).binary()
  let recovery = @codec.recover_wal_from_checkpoint(wal_data, wal_checkpoint)
  for entry in recovery.entries {
    db.append(entry.metric, entry.labels, entry.timestamp_ms, entry.value) catch { error =>
      {
        fail_json("cannot replay WAL: " + error.to_string())
        ()
      }
    }
  }
  let reset_checkpoint = if recovery.checkpoint_error || wal_data.length() != 0 {
    false
  } else {
    match wal_checkpoint {
      Some(checkpoint) => checkpoint.offset_bytes > 0UL
      None => false
    }
  }
  { db, recovery, reset_checkpoint }
}

///|
async fn load_db_for_write(dir : String) -> @core.Database {
  let loaded = load_db(dir)
  match loaded.recovery.stopped_reason {
    Some(reason) => fail_json("cannot append to damaged WAL: " + reason)
    None => ()
  }
  if loaded.reset_checkpoint {
    let checkpoint = @codec.wal_checkpoint(b"", 0UL) catch { error =>
      {
        fail_json("cannot reset WAL checkpoint: " + error.to_string())
        { offset_bytes: 0UL, prefix_sha256: b"" }
      }
    }
    write_snapshot(dir, loaded.db, checkpoint)
  }
  loaded.db
}

///|
async fn write_snapshot(
  dir : String,
  db : @core.Database,
  checkpoint : @codec.WalCheckpoint,
) -> Unit {
  let snapshot = "\{dir}/snapshot.mts"
  let temporary = "\{dir}/snapshot.mts.tmp"
  @fs.write_file(temporary, @codec.encode_database_with_checkpoint(db, Some(checkpoint)) catch { error =>
    {
      fail_json("cannot encode snapshot: " + error.to_string())
      b""
    }
  }, sync=Full)
  @fs.rename(temporary, snapshot, replace=true)
  if @native.sync_directory(dir) != 0 {
    fail_json("cannot sync snapshot directory")
  }
}

///|
async fn append_wal(dir : String, entry : @codec.WalEntry) -> Unit {
  let wal = "\{dir}/wal.mtw"
  let existed = @fs.exists(wal)
  @fs.write_file(wal, @codec.encode_wal_frame(entry), create_mode=OpenOrCreate, append=true, sync=Full)
  if !existed && @native.sync_directory(dir) != 0 {
    fail_json("cannot sync WAL directory")
  }
}

///|
async fn command_insert(args : Array[String]) -> Unit {
  let dir = required_option(args, "--db", "insert requires --db DIR")
  let positional : Array[String] = []
  let mut index = 2
  while index < args.length() {
    if args[index] == "--db" {
      index += 2
    } else {
      positional.push(args[index])
      index += 1
    }
  }
  if positional.length() < 3 {
    fail_json(usage())
    return
  }
  let metric = positional[0]
  let timestamp = @string.parse_int64(positional[1]) catch { _ =>
    {
      fail_json("timestamp must be an integer")
      0L
    }
  }
  let value = @string.parse_double(positional[2]) catch { _ =>
    {
      fail_json("value must be a number")
      0.0
    }
  }
  let labels = parse_labels(positional[3:].to_owned())
  @fs.mkdir(dir, recursive=true, allow_exist=true)
  let db = load_db_for_write(dir)
  db.append(metric, labels, timestamp, value) catch { error =>
    {
      fail_json(error.to_string())
      ()
    }
  }
  let entry : @codec.WalEntry = { metric, labels, timestamp_ms: timestamp, value }
  append_wal(dir, entry)
  let fields : Map[String, Json] = Map([])
  fields["ok"] = @json.to_json(true)
  fields["stats"] = stats_json(db.stats())
  println(Json::object(fields).stringify(indent=2))
}

///|
async fn command_ingest(args : Array[String]) -> Unit {
  let dir = required_option(args, "--db", "ingest requires --db DIR")
  let points_text = required_option(args, "--points", "ingest requires --points N")
  let points = @string.parse_int64(points_text) catch { _ =>
    {
      fail_json("--points must be an integer")
      0L
    }
  }
  if points <= 0 {
    fail_json("--points must be positive")
    return
  }
  @fs.mkdir(dir, recursive=true, allow_exist=true)
  let db = load_db_for_write(dir)
  let labels = @core.Labels::new([("host", "ingest")])
  let mut index = 0L
  while index < points {
    let timestamp = index * 1000L
    let value = (index % 100).to_double()
    db.append("cpu", labels, timestamp, value) catch { error =>
      {
        fail_json(error.to_string())
        ()
      }
    }
    let entry : @codec.WalEntry = { metric: "cpu", labels, timestamp_ms: timestamp, value }
    append_wal(dir, entry)
    index += 1
  }
  let fields : Map[String, Json] = Map([])
  fields["ok"] = @json.to_json(true)
  fields["stats"] = stats_json(db.stats())
  println(Json::object(fields).stringify(indent=2))
}

///|
async fn command_query(args : Array[String]) -> Unit {
  let dir = required_option(args, "--db", "query requires --db DIR")
  let start = required_option(args, "--start", "query requires --start MS")
  let end = required_option(args, "--end", "query requires --end MS")
  let start_ms = @string.parse_int64(start) catch { _ =>
    {
      fail_json("--start must be an integer")
      0L
    }
  }
  let end_ms = @string.parse_int64(end) catch { _ =>
    {
      fail_json("--end must be an integer")
      0L
    }
  }
  let positional : Array[String] = []
  let mut index = 2
  while index < args.length() {
    if args[index] == "--db" || args[index] == "--start" || args[index] == "--end" {
      index += 2
    } else {
      positional.push(args[index])
      index += 1
    }
  }
  if positional.length() == 0 {
    fail_json("query requires a metric")
    return
  }
  let loaded = load_db(dir)
  let db = loaded.db
  let recovered = loaded.recovery.entries.length()
  let stopped = loaded.recovery.stopped_reason
  let result = db.select(positional[0], matchers_of(parse_labels(positional[1:].to_owned())), start_ms, end_ms)
  let fields : Map[String, Json] = Map([])
  fields["series"] = Json::array(result.map(series_json))
  fields["recovered_wal_entries"] = @json.to_json(recovered)
  fields["wal_stopped_reason"] = match stopped {
    Some(reason) => Json::string(reason)
    None => Json::null()
  }
  println(Json::object(fields).stringify(indent=2))
}

///|
async fn command_promql(args : Array[String]) -> Unit {
  let dir = required_option(args, "--db", "promql requires --db DIR")
  let eval_text = required_option(args, "--eval", "promql requires --eval MS")
  let eval_ms = @string.parse_int64(eval_text) catch { _ =>
    {
      fail_json("--eval must be an integer")
      0L
    }
  }
  let mut expression = ""
  let mut index = 2
  while index < args.length() {
    if args[index] == "--db" || args[index] == "--eval" {
      index += 2
    } else {
      expression = args[index]
      index += 1
    }
  }
  if expression.length() == 0 {
    fail_json("promql requires an expression")
    return
  }
  let loaded = load_db(dir)
  let db = loaded.db
  let recovered = loaded.recovery.entries.length()
  let stopped = loaded.recovery.stopped_reason
  let parsed = @promql.parse(expression) catch { error =>
    {
      fail_json(error.to_string())
      @promql.Expr::Selector("", { names: [], values: [] }, None)
    }
  }
  let result = @promql.eval(db, parsed, eval_ms) catch { error =>
    {
      fail_json(error.to_string())
      []
    }
  }
  let fields : Map[String, Json] = Map([])
  fields["series"] = Json::array(result.map(series_json))
  fields["recovered_wal_entries"] = @json.to_json(recovered)
  fields["wal_stopped_reason"] = match stopped {
    Some(reason) => Json::string(reason)
    None => Json::null()
  }
  println(Json::object(fields).stringify(indent=2))
}

///|
async fn command_stats(args : Array[String]) -> Unit {
  let dir = required_option(args, "--db", "stats requires --db DIR")
  let loaded = load_db(dir)
  let db = loaded.db
  let recovered = loaded.recovery.entries.length()
  let stopped = loaded.recovery.stopped_reason
  let fields : Map[String, Json] = Map([])
  fields["stats"] = stats_json(db.stats())
  fields["recovered_wal_entries"] = @json.to_json(recovered)
  fields["wal_stopped_reason"] = match stopped {
    Some(reason) => Json::string(reason)
    None => Json::null()
  }
  println(Json::object(fields).stringify(indent=2))
}

///|
async fn command_recover(args : Array[String]) -> Unit {
  let dir = required_option(args, "--db", "recover requires --db DIR")
  let loaded = load_db(dir)
  if loaded.recovery.checkpoint_error {
    let reason = match loaded.recovery.stopped_reason {
      Some(reason) => reason
      None => "checkpoint mismatch"
    }
    fail_json("cannot checkpoint damaged WAL: " + reason)
    return
  }
  let wal = "\{dir}/wal.mtw"
  let wal_data = if @fs.exists(wal) { (@fs.read_file(wal)).binary() } else { b"" }
  let checkpoint = @codec.wal_checkpoint(wal_data, loaded.recovery.consumed_bytes.to_uint64()) catch { error =>
    {
      fail_json("cannot create WAL checkpoint: " + error.to_string())
      { offset_bytes: 0UL, prefix_sha256: b"" }
    }
  }
  write_snapshot(dir, loaded.db, checkpoint)
  @fs.write_file(wal, b"", sync=Full)
  if @native.sync_directory(dir) != 0 {
    fail_json("cannot sync WAL directory")
  }
  if checkpoint.offset_bytes != 0UL {
    let reset_checkpoint = @codec.wal_checkpoint(b"", 0UL) catch { error =>
      {
        fail_json("cannot reset WAL checkpoint: " + error.to_string())
        { offset_bytes: 0UL, prefix_sha256: b"" }
      }
    }
    write_snapshot(dir, loaded.db, reset_checkpoint)
  }
  let fields : Map[String, Json] = Map([])
  fields["ok"] = @json.to_json(true)
  fields["recovered_wal_entries"] = @json.to_json(loaded.recovery.entries.length())
  fields["wal_stopped_reason"] = match loaded.recovery.stopped_reason {
    Some(reason) => Json::string(reason)
    None => Json::null()
  }
  fields["stats"] = stats_json(loaded.db.stats())
  println(Json::object(fields).stringify(indent=2))
}

///|
fn command_bench(args : Array[String]) -> Unit raise {
  let points_text = required_option(args, "--points", "bench requires --points N")
  let points = @string.parse_int64(points_text) catch { _ =>
    {
      fail_json("--points must be an integer")
      1000000L
    }
  }
  if points <= 0 {
    fail_json("--points must be positive")
    return
  }
  let db = @core.Database::default()
  let series_count = 8
  let base = (points / 8L).to_int()
  let remainder = (points % 8L).to_int()
  let clock = @bench.monotonic_clock_start()
  for series_index in 0..<series_count {
    let labels = @core.Labels::new([("host", "h" + series_index.to_string())])
    let mut count = base
    if series_index < remainder {
      count += 1
    }
    for i in 0..<count {
      db.append("cpu", labels, i.to_int64() * 1000L, (i % 100).to_double() + series_index.to_double())
    }
  }
  let elapsed = @bench.monotonic_clock_end(clock) / 1000000.0
  let query_times : Array[Double] = []
  let mut max_count = base
  if remainder > 0 {
    max_count += 1
  }
  let query_end = max_count.to_int64() * 1000L
  for _ in 0..<100 {
    let query_clock = @bench.monotonic_clock_start()
    let _ = db.select("cpu", [], 0L, query_end)
    query_times.push(@bench.monotonic_clock_end(query_clock) / 1000000.0)
  }
  query_times.sort()
  let p95 = query_times[(query_times.length() * 95 / 100).min(query_times.length() - 1)]
  let mut raw_bytes = 0.0
  let mut encoded_bytes = 0.0
  for (_, series) in db.series.iter() {
    for chunk in series.chunks {
      raw_bytes += chunk.samples.length().to_double() * 16.0
      encoded_bytes += (@codec.encode_chunk(chunk) catch { _ => b"" }).length().to_double()
    }
  }
  let fields : Map[String, Json] = Map([])
  fields["points"] = @json.to_json(db.stats().sample_count)
  fields["series"] = @json.to_json(db.stats().series_count)
  fields["chunks"] = @json.to_json(db.stats().chunk_count)
  fields["elapsed_seconds"] = @json.to_json(elapsed)
  fields["points_per_second"] = @json.to_json(db.stats().sample_count.to_double() / elapsed)
  fields["compression_ratio"] = @json.to_json(raw_bytes / encoded_bytes)
  fields["query_p95_seconds"] = @json.to_json(p95)
  println(Json::object(fields).stringify(indent=2))
}

///|
async fn main {
  let args = @env.args()
  if args.length() < 2 {
    fail_json(usage())
    return
  }
  try {
    match args[1] {
      "insert" => command_insert(args)
      "ingest" => command_ingest(args)
      "query" => command_query(args)
      "promql" => command_promql(args)
      "stats" => command_stats(args)
      "recover" => command_recover(args)
      "bench" => command_bench(args)
      "--help" | "-h" => println(usage())
      _ => fail_json("unknown command: " + args[1])
    }
  } catch {
    _ => fail_json("I/O or command failure")
  }
}
