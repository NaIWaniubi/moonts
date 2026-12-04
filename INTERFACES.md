# MoonTS 接口契约（v1）

> 实现注记（2026-11-29）：MoonBit `0.1.20261023` 对可失败 API 使用 `T raise E`，下文 `Result[T,E]` 草图在实际实现中均改为 raise 风格；生成的 `pkg.generated.mbti` 为最终类型真值。CLI 错误当前输出单个 JSON 到 stdout，退出码 2；成功同样输出 JSON。

本文件先于实现冻结。公共 API 只允许通过 `src/core`、`src/codec`、`src/promql` 暴露；native I/O 仅在 `cmd/main`。

## 1. 核心类型（`@moonts.core`）

```mbt
pub struct Sample {
  timestamp_ms : Int64
  value : Double
}

pub struct Labels {
  names : Array[String]
  values : Array[String]
}

pub struct SeriesKey {
  metric : String
  labels : Labels
}

pub struct Series {
  key : SeriesKey
  chunks : Array[Chunk]
}

pub struct Chunk {
  start_ms : Int64
  samples : Array[Sample]
}

pub struct DatabaseConfig {
  chunk_span_ms : Int64
  max_samples_per_chunk : Int
  retention_ms : Int64
}

pub struct Database {
  config : DatabaseConfig
  mut series : HashMap[String, Series]
  mut last_timestamp_ms : HashMap[String, Int64]
}
```

构造与写入：

```mbt
pub fn Labels::new(pairs : Array[(String, String)]) -> Result[Labels, CoreError]
pub fn Labels::get(self : Labels, name : String) -> String?
pub fn Labels::to_canonical(self : Labels) -> String
pub fn SeriesKey::new(metric : String, labels : Labels) -> Result[SeriesKey, CoreError]
pub fn SeriesKey::id(self : SeriesKey) -> String

pub fn Database::new(config : DatabaseConfig) -> Database
pub fn Database::default() -> Database
pub fn Database::append(
  self : Database,
  metric : String,
  labels : Labels,
  timestamp_ms : Int64,
  value : Double,
) -> Result[Unit, CoreError] raise
pub fn Database::select(
  self : Database,
  metric : String,
  matchers : Array[(String, String)],
  start_ms : Int64,
  end_ms : Int64,
) -> Array[Series]
pub fn Database::query_range(
  self : Database,
  metric : String,
  matchers : Array[(String, String)],
  start_ms : Int64,
  end_ms : Int64,
  step_ms : Int64,
) -> Array[Series]
pub fn Database::apply_retention(self : Database, now_ms : Int64) -> Int
pub fn Database::downsample(self : Database, metric : String, bucket_ms : Int64) -> Int
pub fn Database::stats(self : Database) -> DbStats
pub fn Database::all_series(self : Database) -> Array[Series]
```

`all_series` 返回按 series id 排序的深拷贝，包含 labels、chunks 与 samples；用于 WASM 实验室计算真实 chunk/压缩指标，不暴露可变内部状态。

错误：

```mbt
pub(all) suberror CoreError {
  EmptyMetric
  InvalidLabel(String)
  DuplicateLabel(String)
  OutOfOrder(Int64, Int64)
  NonFiniteValue
  InvalidConfig(String)
}
```

语义：

- `Labels::new` 按 name 排序；name 必须匹配 `[a-zA-Z_][a-zA-Z0-9_]*`；value 可为空。
- `SeriesKey::id` 使用长度前缀编码，禁止有歧义拼接。
- `append` 对同一 series 要求 `timestamp_ms >= last_timestamp_ms`；不同 series 独立。
- `select` 返回按 series id 排序、时间升序的副本；范围闭区间 `[start,end]`。
- `query_range` 对每个 step 取该时刻最近一个样本（Prometheus instant vector lookback 不在 v1 范围）。
- `retention_ms <= 0` 表示不自动保留；`downsample` 返回产生的新桶数。

## 2. 二进制 codec（`@moonts.codec`）

### 2.1 基础读写

```mbt
pub struct Reader { data : Bytes, mut pos : Int32 }
pub fn Reader::new(data : Bytes) -> Reader
pub fn Reader::remaining(self : Reader) -> Int32
pub fn Reader::read_u8(self : Reader) -> Byte raise CodecError
pub fn Reader::read_u32_le(self : Reader) -> UInt32 raise CodecError
pub fn Reader::read_i64_le(self : Reader) -> Int64 raise CodecError
pub fn Reader::read_f64_le(self : Reader) -> Double raise CodecError
pub fn Reader::read_varint(self : Reader) -> Int32 raise CodecError
pub fn Reader::read_string(self : Reader) -> String raise CodecError

pub fn write_u8(buf : Array[Byte], value : Byte) -> Unit
pub fn write_u32_le(buf : Array[Byte], value : UInt32) -> Unit
pub fn write_i64_le(buf : Array[Byte], value : Int64) -> Unit
pub fn write_f64_le(buf : Array[Byte], value : Double) -> Unit
pub fn write_varint(buf : Array[Byte], value : Int32) -> Unit
pub fn write_string(buf : Array[Byte], value : String) -> Unit
pub fn crc32(data : Bytes) -> UInt32
```

- varint 使用 unsigned LEB128 编码 Int32 位模式；解码最多 5 字节，第 5 字节高 4 位必须为 0。
- string 使用 varint 字节长度 + 严格 UTF-8。
- CRC-32/ISO-HDLC，多项式 `0xEDB88320`，初值/异或值 `0xFFFFFFFF`。

### 2.2 chunk

```mbt
pub fn encode_chunk(chunk : Chunk) -> Bytes raise CodecError
pub fn decode_chunk(data : Bytes) -> Chunk raise CodecError
pub fn chunk_compression_ratio(samples : Array[Sample]) -> Double
```

格式（小端）：

| 偏移 | 内容 |
|---|---|
| 0..4 | magic `MTS1` |
| 4 | version = 1 |
| 5 | codec = 1 (dod-xor) |
| 6..10 | sample count u32 |
| 10..18 | first timestamp i64 |
| 18.. | 编码样本 |
| 末尾 4 | 前面所有字节的 CRC32 |

样本编码：

1. 第一个 value 写 8 字节 f64。
2. 后续 timestamp 写 `zigzag(t - prev_t - (prev_t - prev_prev_t))` varint。
3. 后续 value 与上一个 value XOR：
   - `xor == 0`：写 `0x00`。
   - 否则写 `0x01`、有效字节数（1..8）、最低有效置位的字节偏移（0..7）、从最低有效置位到最高有效置位的字节。

### 2.3 WAL

```mbt
pub struct WalEntry {
  metric : String
  labels : Labels
  timestamp_ms : Int64
  value : Double
}
pub fn encode_wal_entry(entry : WalEntry) -> Bytes
pub fn decode_wal_entry(data : Bytes) -> WalEntry raise CodecError
pub fn encode_wal_frame(entry : WalEntry) -> Bytes
pub fn recover_wal(data : Bytes) -> WalRecovery
pub struct WalRecovery {
  entries : Array[WalEntry]
  consumed_bytes : Int
  stopped_reason : String?
}
```

帧格式：`length:u32le + payload + crc32:u32le`，CRC 仅覆盖 payload。`recover_wal` 在首个不完整/非法帧停止；已完整验证的前缀返回，`consumed_bytes` 指向该帧起点。

## 3. snapshot

```mbt
pub fn encode_database(db : Database) -> Bytes raise CodecError
pub fn decode_database(data : Bytes) -> Database raise CodecError
```

magic：`MTSDB001`；随后 u32 series 数；每 series 写 metric、labels、u32 chunk 数、每 chunk 长度与编码字节。解码后重新建立 last timestamp 索引。

## 4. PromQL（`@moonts.promql`）

```mbt
pub enum Expr {
  Selector(String, Labels, Int64?)
  Rate(Expr, Int64)
  SumBy(Array[String], Expr)
  TopK(Int, Expr)
  WindowAgg(WindowAggKind, Expr, Int64)
}
pub enum WindowAggKind { SumOverTime, AvgOverTime, MinOverTime, MaxOverTime }
pub fn parse(input : String) -> Expr raise ParseError
pub fn eval(db : Database, expr : Expr, eval_ms : Int64) -> Array[Series] raise EvalError
```

`ParseError` 是 `Parse(Int, String)` suberror；`EvalError` 覆盖缺少 range、样本不足、零区间和非法表达式。

v1 语法示例：

```text
http_requests_total{job="api"}
rate(http_requests_total{job="api"}[5m])
sum by (job) (rate(http_requests_total[5m]))
topk(3, sum by (job) (rate(http_requests_total[5m])))
avg_over_time(http_requests_total[5m])
```

- duration 支持 `ms|s|m|h|d|w|y`，必须为正。
- range 为左开右闭 `(eval-duration, eval]`；`rate` 至少需要两个点。
- `rate` 使用 `(last-first)/(last_ts-first_ts)` 并做 Prometheus 边界外推；v1 对相等时间戳返回错误。
- `sum by` 保留分组标签，丢弃 metric name；无分组标签时输出空 labels。
- `topk` 按 value 降序，数量为 k；并列按 series id 稳定排序。
- parser 错误包含 offset 与 message。

## 5. CLI 契约

```text
moonts insert --db DIR metric timestamp_ms value [key=value ...]
moonts ingest --db DIR --points N
moonts query --db DIR metric [key=value ...] --start MS --end MS
moonts promql --db DIR EXPR --eval MS
moonts recover --db DIR
moonts stats --db DIR
moonts bench --points N
```

- 成功与错误 stdout 均为单个 JSON 值；错误退出码 2。
- `--db` 目录包含 `snapshot.mts` 与 `wal.mtw`。
- `insert`/`ingest` 先写 WAL 并 sync，再更新内存；启动时 snapshot + WAL 恢复。
- `recover` 重放 WAL 并原子写 snapshot；尾部损坏记录被截断并报告。
- `ingest` 是崩溃测试工作负载，不适合作为高吞吐批量 API。

## 6. WASM 协议

### 6.1 旧协议（保持兼容）

```text
["moonts-web", "demo", points]
["moonts-web-v1", "demo", points]
["moonts-web", "stats"]
["moonts-web-v1", "stats"]
```

- `demo` 输出 `{"series":[...]}`，每个 series 含 `samples`。
- `stats` 输出 `{"series":0,"samples":0}`（旧协议使用空数据库）。
- `argv[0]` 不参与命令分派，因此裸 `moonts-web` 与显式 `moonts-web-v1` 均兼容。

### 6.2 v2 实验室协议

```text
["moonts-web-v2", "write", points, metric, start_ms, step_ms, base, amplitude, seed]
["moonts-web-v2", "query", snapshot_hex, wal_hex, expr, eval_ms, runs]
["moonts-web-v2", "fault", snapshot_hex, wal_hex, mode]
["moonts-web-v2", "recover", snapshot_hex, wal_hex]
```

协议为**无状态调用**：核心不依赖跨调用内存，浏览器保存返回的 `state.snapshot_hex` 与 `state.wal_hex` 并在下一次调用传回。所有输出为单个 JSON 字符串。

#### write

- `points` 限制为 `1..10000`；`step_ms > 0`。
- 创建一个 metric，labels 固定为 `host="web", job="lab"`。
- 快照为空数据库，全部样本写入 WAL；因此 query/recover 不会重复追加。
- 返回 `protocol`、`command`、`state`、`metrics`、`chunks`、`wal`、`series`。

#### query

- 解码 snapshot，调用 `recover_wal` 重放有效前缀，然后执行 PromQL 子集。
- `runs` 限制为 `1..100`；每次运行由 MoonBit monotonic clock 包围真实 evaluator 调用。
- 返回 `series`、`query.samples_ms`、`query.p50_ms`、`query.p95_ms`、`metrics`、`chunks`、`wal`。
- `monotonic_clock_end` 返回微秒，协议除以 `1000.0` 转为毫秒。

#### fault

- `mode="torn"`：删除 WAL 最后 3 字节，制造 `truncated frame payload`。
- `mode="crc"`：翻转最后一个完整帧 payload 的首字节，制造 `frame CRC mismatch`。
- 返回损坏后的 `state`、`fault`、真实 `wal.frames` 与损坏前 `metrics`。

#### recover

- 只接受首个非法帧之前、长度与 CRC 均完整的前缀。
- 将有效前缀重放进数据库，编码新 snapshot，并把输出 WAL 截断为空。
- 返回 `before`、`after`、`lost_samples`、`stopped_reason`、`recovery`、`input_wal`、`output_wal`、`chunks`、`series`、`state`。
- `before.sample_count = after.sample_count + lost_samples`；每个被拒绝的尾帧计一个丢失样本。

### 6.3 指标定义

| 字段 | 定义 |
|---|---|
| `metrics.sample_count` | 核心数据库真实样本数；recover 的 before 额外计入首个被拒绝帧 |
| `metrics.raw_bytes` | 样本数 × 16（timestamp i64 + value f64） |
| `metrics.encoded_bytes` | 所有 chunk 调用 `encode_chunk` 后的真实字节数 |
| `metrics.compression_ratio` | `raw_bytes / encoded_bytes` |
| `metrics.saved_percent` | `(1 - encoded_bytes/raw_bytes) × 100` |
| `query.p95_ms` | 真实 WASM PromQL 调用耗时的 p95，单位毫秒 |
| `wal.frames[].status` | `valid` / `truncated` / `crc_mismatch` / `invalid_length` |
| `recovery.timeline` | scan → verify → replay → checkpoint 四步真实恢复记录 |

### 6.4 边界

- 浏览器刷新即丢失实验状态；v2 不提供 IndexedDB/localStorage 持久化。
- WAL 扫描在首个非法帧停止，不声称恢复其后的帧。
- p95 包含宿主单调时钟与 JS/WASM 调用开销，不是磁盘 fsync 延迟。
- 旧协议与 v2 共用同一 MoonBit core/codec/promql，但 v2 不是完整 Prometheus 远程 API。
