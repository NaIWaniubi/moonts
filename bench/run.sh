#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash ../scripts/build-lock.sh moon build --target native --release cmd/main
_build/native/release/build/cmd/main/main.exe bench --points "${1:-1000000}" | tee bench/latest.json
