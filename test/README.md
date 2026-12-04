# MoonTS test guide

| Command | Purpose |
|---|---|
| `moon test -j 1` | all MoonBit unit, contract, and mutation tests |
| `node test/web_node_check.mjs` | 旧 WASM demo 协议 smoke |
| `node --test test/web_protocol_test.mjs` | 旧协议 + v2 write/query/fault/recover 契约（8 条） |
| `python test/web_ui_smoke.py` | 浏览器三实验与移动端布局 smoke（先运行 `node web/serve.mjs 28654`） |
| `node test/cli_contract.mjs` | native CLI end-to-end contract |
| `bash test/crash_recovery.sh` | Unix forced-kill WAL recovery |
| `powershell -NoProfile -ExecutionPolicy Bypass -File test/crash_recovery.ps1` | Windows forced-kill WAL recovery |
| `python -I scripts/promql_crosscheck.py --promtool /path/to/promtool` | PromQL reference comparison |
| `bash bench/run.sh 1000000` | reproducible core benchmark |

The PromQL fixture is validated by Prometheus 3.5.0 `promtool`; the cross-check script then loads the same samples into MoonTS and compares labels and values with a `1e-9` tolerance.
