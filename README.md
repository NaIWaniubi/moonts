# MoonTS

**Embedded time-series database in pure MoonBit — compressed chunks, recoverable WAL, and a testable PromQL subset.**

MoonTS stores `metric + labelset` series in time-partitioned chunks, compresses timestamps with delta-of-delta and floats with Gorilla-style XOR encoding, and exposes the same core through a native CLI and a WASM browser demo.

## Quick start

```bash
moon update
moon check --deny-warn
moon test -j 1

moon build --target native --release cmd/main
bin=_build/native/release/build/cmd/main/main.exe

$bin insert --db _build/demo cpu 0 1.5 host=a zone=z
$bin insert --db _build/demo cpu 1000 2.5 host=a zone=z
$bin query  --db _build/demo cpu host=a --start 0 --end 2000
$bin promql --db _build/demo 'rate(cpu[3s])' --eval 2000
$bin stats  --db _build/demo
$bin recover --db _build/demo
```

`insert` appends a CRC-protected WAL frame and syncs it before updating memory. Startup replays `snapshot.mts` + `wal.mtw`; `recover` writes a new snapshot atomically and truncates the WAL.

## 浏览器恢复实验室

```bash
bash web/build.sh
node web/serve.mjs 8080
```

打开 `http://127.0.0.1:8080`。页面预置三组可操作实验：

1. **正常写入**：生成样本，执行 PromQL，展示 chunk 压缩、WAL 帧与查询 p95。
2. **崩溃恢复**：撕裂 WAL 尾帧，重启恢复有效前缀，对比恢复前后点数与 `stopped_reason`。
3. **损坏拒绝**：翻转末帧载荷，核心以 CRC 拒绝损坏帧，检查点后继续查询。

浏览器只保存核心返回的不透明 `snapshot_hex` / `wal_hex`。写入、PromQL、故障注入、WAL 扫描、恢复与指标计算全部在 MoonBit WASM 核心完成；页面不实现数据库语义。`web/serve.mjs` 为 `.mjs` 与 `.wasm` 提供正确 MIME，避免 Windows Python 静态服务器把模块脚本作为 `text/plain` 返回。

Node smoke（同时覆盖旧协议与 v2 新协议）：

```bash
node --test test/web_protocol_test.mjs
node test/web_node_check.mjs
```

浏览器自动化 smoke（需要 Playwright）：

```bash
node web/serve.mjs 28654
# 另一个终端
python test/web_ui_smoke.py
```

## Architecture

| Package | Responsibility |
|---|---|
| `src/core` | labels, series, chunks, append/select/range, retention, downsampling |
| `src/codec` | varints, CRC-32, delta-of-delta/XOR chunk codec, snapshot, WAL frames |
| `src/promql` | parser and evaluator for the frozen PromQL subset |
| `cmd/main` | native filesystem, CLI, JSON output, benchmark |
| `src/web` | WASM 入口、旧 demo/stats 兼容、`moonts-web-v2` 无状态 write/query/fault/recover 协议 |
| `test`, `bench`, `scripts` | contracts, crash/fuzz checks, external cross-check, reproducible benchmark |

Core packages have no filesystem dependency. Native I/O is isolated in `cmd/main`.

## PromQL subset

Supported:

```text
metric{label="value"}
metric{label="value"}[5m]
rate(metric[5m])
sum by (job) (rate(metric[5m]))
topk(3, sum by (job) (rate(metric[5m])))
sum_over_time(metric[5m])
avg_over_time(metric[5m])
min_over_time(metric[5m])
max_over_time(metric[5m])
```

Semantics are intentionally explicit: range selectors are left-open/right-closed `(t-range, t]`; exact label matchers only; `rate` implements Prometheus boundary extrapolation and requires at least two samples. Unsupported syntax returns a positioned parse error.

## Quality evidence

| Check | Local result |
|---|---|
| MoonBit unit/mutation tests | **46/46** |
| `moon check --deny-warn` | passed |
| Native release build | passed |
| WASM release build + Node smoke | passed, 32 samples |
| v2 协议契约 | **8/8 passed**：旧协议 2 条 + write/query/torn/crc/recover 6 条 |
| 浏览器三实验 | **3 passed**：180 点基线、240→239 撕裂恢复、180→179 CRC 拒绝；移动端横向溢出 0 |
| p95 单位回归 | 红测 7/8 → 修复后 8/8；核心微秒正确转换为毫秒 |
| PromQL reference | promtool 3.5.0 `SUCCESS`; 4/4 MoonTS cases matched |
| Forced termination | 488 WAL-recovered samples preserved through snapshot recovery |
| 1,000,000-point benchmark | 717,045 points/s; 2.92× compression; query p95 52.90 ms |
| Mutation/truncation | 3,000 mutated inputs + all truncated chunk prefixes, no panic |

Raw evidence: [`submission/EVIDENCE.md`](submission/EVIDENCE.md), [`bench/RESULTS.md`](bench/RESULTS.md), [`bench/latest.json`](bench/latest.json).

Reproduce external validation:

```bash
python -I scripts/promql_crosscheck.py --promtool /path/to/promtool
powershell -NoProfile -ExecutionPolicy Bypass -File test/crash_recovery.ps1
# Linux/macOS:
bash test/crash_recovery.sh
```

## Boundaries

- Single-process, append-only, non-decreasing timestamps per series.
- No distributed replication, remote write, service discovery, TLS, or full PromQL.
- NaN and infinity are rejected.
- The WASM demo is in-memory; browser persistence is the host's responsibility.
- `moonts-web-v2` is stateless per call: the page must retain the returned hex snapshot/WAL. A reload discards the experiment.
- A v2 `write` creates one metric with `host="web", job="lab"` and at most 10,000 samples; it is a lab workload, not a batch ingestion API.
- `torn` removes the last three WAL bytes; `crc` flips the first payload byte of the last complete frame. Recovery accepts only the verified prefix before the first invalid frame.
- Query p95 is measured around real WASM evaluator calls with the host monotonic clock; it includes host-clock and call overhead, not disk sync latency.
- The benchmark measures core CPU/memory behavior, not disk sync throughput.

## Dependencies and licenses

- `moonbitlang/core` (MoonBit `0.1.20261023`) — Apache-2.0 with additional upstream attributions. The WASM build uses `bench`, `env`, `json`, `math`, `string`, `encoding/utf8`, `debug`, and `hashmap`; the full upstream notice is preserved in [`NOTICE`](NOTICE).
- `moonbitlang/x` 0.5.6 — Apache-2.0; `x/crypto` is used by the codec and is therefore part of the WASM dependency closure.
- `moonbitlang/async` 0.22.4 — Apache-2.0, native filesystem/runtime for the CLI only.
- Prometheus 3.5.0 `promtool` — Apache-2.0, external validation only; not a runtime or distributed dependency.

MoonTS is Apache-2.0. The complete dependency-to-artifact map is in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). The browser distribution carries adjacent copies at [`web/LICENSE-APACHE-2.0.txt`](web/LICENSE-APACHE-2.0.txt), [`web/NOTICE`](web/NOTICE), and [`web/THIRD_PARTY_NOTICES.md`](web/THIRD_PARTY_NOTICES.md). `web/build.sh` refreshes these files and `node scripts/check_third_party.mjs` rejects missing or divergent copies.
