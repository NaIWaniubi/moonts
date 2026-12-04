#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
moon build --target wasm --release src/web
cp _build/wasm/release/build/src/web/web.wasm web/main.wasm
printf 'staged web/main.wasm (%s bytes)\n' "$(wc -c < web/main.wasm)"
