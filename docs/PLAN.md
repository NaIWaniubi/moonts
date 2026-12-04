# MoonTS 实施计划

## 目标

交付一个纯 MoonBit 嵌入式时序数据库：同一核心支持 native CLI 与 WASM Demo，具备 series/labelset、时间分区 chunk、delta-of-delta + Gorilla 风格压缩、CRC 校验 WAL、崩溃恢复、保留/降采样和可客观对拍的 PromQL 子集。

## 参照与范围

- 参照：Prometheus TSDB、PromQL 语义、InfluxDB 的标签模型。
- v1 明确支持：单机、单进程、追加写；每 series 时间戳非降序；毫秒时间戳；标签精确匹配；range selector；`rate`；`sum by`；`topk`；`*_over_time` 窗口函数。
- v1 明确不支持：分布式、远程写、Prometheus 服务发现、完整 PromQL、乱序写入、交互式 SQL。所有限制必须在 README 和 CLI 帮助可见。

## 切片

### S0 工程与契约

- `moon.mod`、包边界、CI、文档、Git 忽略规则。
- 核心包不导入文件系统；native CLI 独占 I/O。

### S1 数据模型与 codec（TDD）

- `Labels` 规范化：按 label name 排序，拒绝空 name、重复 name。
- `SeriesKey` 稳定字符串编码，避免拼接歧义。
- 二进制读写：u8/u32/i64/f64、zigzag varint、length-prefixed UTF-8、CRC-32。
- 黄金向量：`123456789 -> CRC32 0xCBF43926`；varint 边界；Unicode labels；负时间戳。

### S2 chunk 与压缩

- chunk 最大 120 samples；时间分区默认 2 小时。
- 时间戳 delta-of-delta zigzag varint。
- 浮点 XOR Gorilla 风格编码：零 XOR 单字节，非零写有效字节区间。
- 编码/解码严格校验 magic、version、count、CRC、截断和规范化。

### S3 内存存储与查询

- `Database::append`、`select`、`query_range`。
- 每 series 内部 chunk 列表；跨 chunk 查询合并。
- 保留策略与降采样（按时间桶聚合）。
- 负例：乱序时间戳、非法标签、空 metric、NaN/Inf 策略（v1 拒绝非有限值）。

### S4 WAL 与恢复

- WAL 帧：length + payload + CRC32；payload 包含完整 append 记录。
- 恢复读取完整帧；遇到尾部截断/CRC 错误停止，返回已恢复记录数与原因。
- snapshot 原子替换；native CLI 用临时文件 + rename。
- kill -9 验收：批量写入 → 强制终止 → 重开 → 数据不丢失（已确认 WAL 帧）。

### S5 PromQL 子集

- 词法/语法：metric、`{...}`、`[duration]`、函数调用、`by`、`topk`。
- evaluator：range/rate/sum by/topk/窗口聚合。
- 错误带字节位置；不支持语法返回明确错误。
- 对拍：Prometheus `promtool test rules` 适配用例 + 独立 Python 参考计算。

### S6 native CLI

- `insert`、`query`、`recover`、`stats`、`bench`。
- JSON 输出稳定；错误退出码 2，成功 0。
- 真实文件持久化与 WAL 追加。

### S7 WASM Demo

- 浏览器内插入序列、执行查询、绘制折线、显示压缩比。
- Node smoke 使用相同 WASM 协议。
- 明确 WASM 无 native 文件系统，持久化由调用方负责。

### S8 验收与交付

- 1,000,000 点 benchmark；压缩率、写入吞吐、p95 查询。
- mutation/fuzz：截断、位翻转、超长 varint、非法 UTF-8、CRC 损坏。
- clean clone、独立 review、至少 10 个有效提交。

## 验收断言

| ID | 断言 | 命令/证据 |
|---|---|---|
| TS-A1 | check 0 warning | `moon check --deny-warn` |
| TS-A2 | 单测全绿 | `moon test -j 1` |
| TS-A3 | chunk round-trip 逐点一致 | codec 单测 + `test/chunk_vectors.json` |
| TS-A4 | WAL 截断可恢复 | `test/recovery_wbtest.mbt` + CLI kill 脚本 |
| TS-A5 | PromQL 子集与参考一致 | `scripts/promql_crosscheck.py` |
| TS-A6 | 100 万点 benchmark 有原始输出 | `bench/RESULTS.md` + `bench/latest.json` |
| TS-A7 | native + WASM 构建 | CI 与 `submission/EVIDENCE.md` |
| TS-A8 | 10+ 有效提交、无 push | `scripts/commit_audit.sh` |

## 风险与回滚

- PromQL 完整语义外延较大：v1 只承诺冻结子集，官方对拍只运行适配集。
- kill -9 在 Windows 用 `taskkill /F`，Linux/macOS 用 `kill -9`；脚本按平台分派。
- 压缩格式变更必须升版本；旧版本读取器保留或明确拒绝。
