# MoonTS delivery evidence

All results below were produced locally on 2026-11-29. Paths are relative to the repository root.

## Toolchain

```text
moon 0.1.20261023 (3778465 2026-10-23)
git version 2.55.0.windows.3
node v24.22.1
AMD Ryzen 7 7435H, 8 cores / 16 logical processors
Windows 10.0.22631 x64
```

## Gates

| Gate | Command | Result |
|---|---|---|
| Type check | `moon check --deny-warn` | passed |
| Tests | `moon test -j 1` | 28/28 passed |
| Native | `moon build --target native --release cmd/main` | passed |
| WASM | `moon build --target wasm --release src/web` | passed |
| WASM smoke | `node test/web_node_check.mjs` | 32 samples, 1 series |
| CLI contract | `node test/cli_contract.mjs` | insert/query/promql/recover passed |
| PromQL reference | `promtool test rules fixtures/promql_rules.test.yml` | `SUCCESS` |
| PromQL cross-check | `python -I scripts/promql_crosscheck.py --promtool ...` | 4/4 cases passed |
| Crash recovery | `test/crash_recovery.ps1` | forced termination; 488 samples preserved |
| Benchmark | `bash bench/run.sh 1000000` | see `bench/latest.json` |
| Clean clone | `git clone --local . _build/clean-clone` then update/check/test/native/wasm/smokes | passed, 28/28 tests |

## Raw artifacts

- `bench/latest.json` — one-million-point benchmark output.
- `submission/evidence/promql-crosscheck.json` — promtool and MoonTS comparison.
- `submission/evidence/crash-recovery.json` — forced-kill recovery result.
- `submission/evidence/*.log` — captured gate logs when running `scripts/verify-project.sh`.

## Not claimed

- GitHub Actions has not been run from this local workspace; the workflow file is provided for CI.
- Full PromQL conformance is not claimed; only the documented subset and promtool-validated fixture are covered.
- The benchmark is not a comparison against Prometheus production throughput.

## 独立审查整改

- 损坏 WAL 尾部时，`insert`/`ingest` 现在在追加前返回退出码 2，WAL 字节保持不变；查询仍读取有效前缀，`recover` 后可继续写入。
- 回归：`node --test test/wal_corruption.mjs` 1/1 通过。

## 最终总验收（2026-11-30）

- 审查修复后重新执行串行 `check --deny-warn`、`test -j 1`、native release、WASM 与 CLI help，全部通过。
- 外部对拍与专项回归重新执行通过。
- 使用新的 `git clone --no-hardlinks` 从最终提交重新构建，`moon update`、check、test、native、WASM 与 smoke 全部通过。
- 原始日志：`evidence/final-gates.log`、`evidence/final-external.log`、`evidence/final-clean-clone.log`。

## 奖项级恢复实验室升级（2026-11-30）

### 实现范围

- 新增 `moonts-web-v2` 无状态协议：`write`、`query`、`fault`、`recover`。
- 新增只读 `Database::all_series`，用于真实 chunk/压缩指标。
- 浏览器实验室预置正常写入、崩溃恢复、损坏拒绝三组实验。
- WAL 帧、chunk 编码字节、查询 p95、恢复时间线、恢复前后点数与 `stopped_reason` 均来自 MoonBit WASM 核心。
- 保留 `moonts-web` / `moonts-web-v1` 的 `demo` 与 `stats` 旧协议。

### Node 协议契约

命令：

```text
node --test test/web_protocol_test.mjs
```

真实输出：

```text
✔ old bare demo protocol remains compatible (6.7176ms)
✔ old versioned demo and stats protocols remain compatible (2.2335ms)
✔ v2 write returns real chunk, compression, and WAL frame metrics (16.5182ms)
✔ v2 PromQL query executes in WASM and reports p95 (23.0683ms)
✔ v2 torn WAL fault is visible before recovery (23.2565ms)
✔ v2 restart recovers the valid prefix and reports stopped_reason (22.5265ms)
✔ v2 CRC corruption rejects the damaged frame and checkpoints the prefix (20.7269ms)
✔ v2 clean recovery preserves every sample and has no stop reason (9.301ms)
ℹ tests 8
ℹ suites 0
ℹ pass 8
ℹ fail 0
ℹ cancelled 0
ℹ skipped 0
ℹ todo 0
ℹ duration_ms 298.5963
```

旧 smoke：

```text
$ node test/web_node_check.mjs
moonts wasm smoke: 32 samples, 1 series
```

### p95 单位回归

浏览器实测首次显示约 `600000 ms`，定位为 MoonBit `monotonic_clock_end` 返回微秒而被误按纳秒转换。新增回归断言 `p95_ms < 1000` 后观察到真实红测：

```text
ℹ tests 8
ℹ pass 7
ℹ fail 1
AssertionError [ERR_ASSERTION]: p95 unit regression: 602499.9999999921 ms
```

修复为 `/ 1000.0` 后，主线程重建 staged WASM，Node 契约恢复 8/8；浏览器复测 p95 为 `0.300 ms`。

### 浏览器三实验

命令：`python test/web_ui_smoke.py`（由 `node web/serve.mjs 28654` 提供静态服务）。

真实输出摘要：

```text
browser smoke: 3 passed
normal: 180 samples, 2 chunks, 1.50× compression, p95 0.300 ms, 180 WAL frames
crash: 240 -> 239 samples, stopped_reason=truncated frame payload, 4 timeline entries
corrupt: 180 -> 179 samples, stopped_reason=frame CRC mismatch
mobile_overflow_px: 0
console_errors: []
page_errors: []
```

截图：

- `evidence/recovery-lab-desktop.png`
- `evidence/recovery-lab-mobile.png`

### 本轮未宣称

- 主线程已串行执行 `moon check --deny-warn`、`moon test -j 1`（28/28）、native release、WASM 重建、Node 协议 8/8、PromQL 外部对拍与浏览器三实验，全部通过。
- 浏览器状态不持久化，刷新页面后实验丢失。
- p95 是核心 evaluator 的宿主时钟测量，不是生产磁盘同步延迟。
- WAL 恢复在首个非法帧停止；不声称修复其后的数据。

## 联合审查加固

- 修复 WAL 帧长度比较中的整数溢出风险：先确认剩余字节至少 8，再用 `length > remaining - 8` 判断，避免 `length + 4` 回绕后进入越界切片。
- 新增最大帧长度回归：`0x7fffffff` 长度头在短输入上稳定返回 `truncated frame payload`，不 panic。
- 回归：MoonBit 28/28、Node 协议 8/8、native/WASM 全部通过。

## 最终 critic 整改（2026-11-30）

- 新增 snapshot v2 `MTSDB002`，内嵌 WAL checkpoint offset 与前缀 SHA-256；继续兼容 `MTSDB001`。
- WAL 启动恢复先验证 checkpoint，只重放已并入 snapshot 的后缀，避免 checkpoint 崩溃窗口重复样本。
- `recover` 采用两阶段 snapshot：写旧 WAL checkpoint → 截断 WAL → 写零 checkpoint；写路径会补正“snapshot A + 空 WAL”中间态后再 append。
- checkpoint hash/offset 不匹配时返回受控错误，拒绝继续 append 或 checkpoint。
- 主线程串行复验：check 通过；MoonBit 35/35；native/WASM 150,192 字节；Node smoke 与 CLI checkpoint 契约通过；PromQL 4/4。
- 原始日志：`evidence/review-fix-gates.log`。

### snapshot 目录持久化最终复核补修

- 新增 native `sync_directory`：POSIX 使用 `fsync(dirfd)`，Windows 使用目录句柄 `FlushFileBuffers`。
- `write_snapshot` 在原子 rename 后同步目录项，之后才允许 WAL 截断或 checkpoint reset 后的 append。
- WAL 首次创建后同步目录项；后续 append 仍使用文件 `sync=Full`。
- `recover` 创建或截断 WAL 后同样同步目录项，避免空 WAL 目录项未持久化导致首次 append 丢失。
- 主线程复验：MoonBit 37/37、native/WASM 150,192 字节、Node smoke、CLI checkpoint 契约、PromQL 4/4。

## 2026-12-05 optimization

- Added regressions for 64-bit varint overflow, non-finite chunk values, decreasing chunk timestamps, overflow-safe downsampling, and range queries at the Int64 boundary.
- `moon check --deny-warn`: passed.
- `moon test -j 1`: 42/42 passed.
- Native release build: passed.
- WASM release build and Node smoke: passed; staged `web/main.wasm` 150,617 bytes.

## 2026-12-05 critic remediation

- Prevented retention cutoff underflow from deleting valid samples.
- Clamped underflowing downsample bucket starts to `Int64::MIN`.
- Made chunk encoding reject non-finite values and decreasing timestamps.
- Added regressions for all three cases; MoonBit tests are now 46/46.

## 2026-12-05 promtool installation and rerun

- Installed Prometheus 3.5.0 at `E:\myzcode\tools\prometheus\prometheus-3.5.0.windows-amd64\promtool.exe`.
- Reran `python -I scripts/promql_crosscheck.py --promtool <promtool>`: `promtool=SUCCESS`, 4/4 cases matched.

## 2026-12-08 许可与分发整改

- 固定 `moonbitlang/core` NOTICE 快照 `e258d114cac4c458dfc7be6b31ada7ce35bbefc0`，逐字保留在根目录 `NOTICE`。
- 新增 `THIRD_PARTY_NOTICES.md`，列明 WASM 实际依赖的 8 个 `moonbitlang/core/*` 模块、`moonbitlang/x/crypto`，以及 CLI 专用 `moonbitlang/async`。
- `web/build.sh` 现在同步 `web/LICENSE-APACHE-2.0.txt`、`web/NOTICE`、`web/THIRD_PARTY_NOTICES.md`，并运行 `node scripts/check_third_party.mjs` 校验根目录与浏览器副本一致。
- CI 增加第三方分发门禁，上传产物包含 LICENSE、NOTICE 与第三方清单。
- 本轮复验：`moon check --deny-warn` 通过；MoonBit 46/46；native/WASM 构建通过；第三方门禁通过；WASM 协议测试 8/8；CLI insert/query/promql/recover/checkpoint 契约通过。
