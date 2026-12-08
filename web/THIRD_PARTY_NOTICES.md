# MoonTS third-party notices

MoonTS itself is licensed under Apache-2.0; see `LICENSE`. This file records third-party software that is compiled into, shipped with, or used to validate MoonTS.

## Distributed with the WASM build

| Component | Version / source | Use in MoonTS | License | Notice handling |
|---|---|---|---|---|
| `moonbitlang/core` | MoonBit toolchain `0.1.20261023 (3778465)`; NOTICE snapshot [`e258d114cac4c458dfc7be6b31ada7ce35bbefc0`](https://github.com/moonbitlang/core/blob/e258d114cac4c458dfc7be6b31ada7ce35bbefc0/NOTICE) | Standard library modules compiled into `web/main.wasm` | Apache-2.0, with additional attributions in `NOTICE` | Upstream NOTICE preserved verbatim in root `NOTICE` and `web/NOTICE` |
| `moonbitlang/core/bench` | toolchain core | WASM benchmark helpers | Apache-2.0 + `NOTICE` | included in `NOTICE` |
| `moonbitlang/core/env` | toolchain core | WASM environment access | Apache-2.0 + `NOTICE` | included in `NOTICE` |
| `moonbitlang/core/json` | toolchain core | JSON protocol | Apache-2.0 + `NOTICE` | included in `NOTICE` |
| `moonbitlang/core/math` | toolchain core | numeric helpers | Apache-2.0 + `NOTICE` | included in `NOTICE` |
| `moonbitlang/core/string` | toolchain core | string helpers | Apache-2.0 + `NOTICE` | included in `NOTICE` |
| `moonbitlang/core/encoding/utf8` | toolchain core | UTF-8 codec paths | Apache-2.0 + `NOTICE` | included in `NOTICE` |
| `moonbitlang/core/debug` | toolchain core | debug/error helpers | Apache-2.0 + `NOTICE` | included in `NOTICE` |
| `moonbitlang/core/hashmap` | toolchain core | label and query maps | Apache-2.0 + `NOTICE` | included in `NOTICE` |
| `moonbitlang/x` | `0.5.6` | `x/crypto` CRC/hash support used by the codec and therefore by WASM | Apache-2.0 | root `LICENSE`; no separate upstream NOTICE is present in the resolved package |

The WASM dependency closure is derived from `src/web/moon.pkg`, `src/codec/moon.pkg`, `src/core/moon.pkg`, and `src/promql/moon.pkg`. `web/build.sh` stages the license files next to `web/main.wasm`, and `node scripts/check_third_party.mjs` fails if the staged copies are missing or diverge from the root copies.

## Native CLI dependencies

| Component | Version | Use in MoonTS | License | Distribution |
|---|---|---|---|---|
| `moonbitlang/async` | `0.22.4` | native filesystem/runtime helpers | Apache-2.0 | CLI only; not part of `web/main.wasm` |
| `moonbitlang/x` | `0.5.6` | process exit and native helpers | Apache-2.0 | CLI and codec |
| `moonbitlang/core` | toolchain `0.1.20261023 (3778465)` | native standard library | Apache-2.0 + `NOTICE` | native CLI |

## External validation only

| Component | Version | Use | License | Distributed? |
|---|---|---|---|---|
| Prometheus `promtool` | `3.5.0` | independent PromQL fixture validation | Apache-2.0 | No; invoked only by `scripts/promql_crosscheck.py` |

## Source records

- MoonBit core: <https://github.com/moonbitlang/core>
- MoonBit x: <https://github.com/moonbitlang/x>
- MoonBit async: <https://github.com/moonbitlang/async>
- Prometheus: <https://github.com/prometheus/prometheus>

The upstream MoonBit core NOTICE contains additional licenses and attributions for adapted fdlibm, V8, Go, musl, FreeBSD, Orson Peters, and related code. Those notices are not replaced by this summary; the full text in `NOTICE` is the controlling attribution record.
