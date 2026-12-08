# MoonTS 申报书底稿

## 项目名称

MoonTS — 纯 MoonBit 嵌入式时序数据库

## 痛点

边缘设备、浏览器工具和教学实验需要一个可嵌入、可审计、无需外部服务的时间序列核心。现有方案要么依赖大型服务，要么让使用者承担二进制格式、压缩和恢复语义的复杂度。

## 方案

MoonTS 用纯 MoonBit 实现标签序列、时间分区 chunk、delta-of-delta 时间戳压缩、Gorilla 风格浮点 XOR 压缩、CRC WAL、快照恢复、保留/降采样和 PromQL 子集。同一核心编译为 native CLI 与 WASM Demo。

## 生态增量

- MoonBit 生态内稀缺的“存储 + 压缩 + 恢复 + 查询”纵向闭环。
- 核心零文件系统依赖，可嵌入其他 MoonBit 项目。
- 二进制格式、错误模型和 PromQL 子集边界全部文档化。
- 用 promtool、真实 kill -9、mutation 和百万点基准提供客观真值。

## 关键实现

1. 规范化 labelset 与稳定 series id。
2. 时间分区 chunk 与样本数限制。
3. delta-of-delta + XOR 编解码和 CRC-32 完整性校验。
4. append-only WAL、尾部截断恢复、原子 snapshot 替换。
5. `rate` 边界外推、`sum by`、`topk`、窗口聚合。
6. native/WASM 同核驱动。

## 验证结果

- 46/46 MoonBit 测试，`moon check --deny-warn` 通过。
- promtool 3.5.0 验证 fixture，4/4 MoonTS 查询对拍一致。
- 强制终止 ingest 后恢复 488 个已确认样本，snapshot 重放数量一致。
- 100 万点：717,045 points/s，压缩比 2.92×，查询 p95 52.90 ms。
- 3,000 个 mutation 输入与全部 chunk 截断前缀无 panic。

## 演示

native CLI 完成 insert → query → PromQL → recover；WASM 页面生成序列、绘图并展示 JSON。三分钟内可完整展示“写入—压缩—查询—崩溃恢复”。

## 边界与后续

v1 为单进程追加写，不支持分布式、远程写和完整 PromQL。后续增加乱序写入、对象存储后端与更广 PromQL 覆盖。

## 开源许可

MoonTS 本体采用 Apache-2.0，仓库根目录提供 `LICENSE`。WASM 实际编译进入 `moonbitlang/core` 的 `bench/env/json/math/string/encoding/utf8/debug/hashmap` 模块，并使用 `moonbitlang/x/crypto`；相关版本、来源和许可映射见 `THIRD_PARTY_NOTICES.md`。`moonbitlang/core` 上游 NOTICE 已固定快照并逐字保留在根目录与 `web/NOTICE`，浏览器产物同目录附带 Apache-2.0 全文和第三方清单。`web/build.sh` 每次构建同步这些文件，CI 运行 `node scripts/check_third_party.mjs` 校验分发完整性。
