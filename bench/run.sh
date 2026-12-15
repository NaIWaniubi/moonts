#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
moon build --target native --release cmd/main
bin=_build/native/release/build/cmd/main/main.exe
if [ ! -f "$bin" ]; then
  bin=_build/native/release/build/cmd/main/main
fi
"$bin" bench --points "${1:-1000000}" | tee bench/latest.json
