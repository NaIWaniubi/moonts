#!/usr/bin/env bash
set -euo pipefail
moon check --deny-warn
moon test -j 1
moon build --target native --release cmd/main
bash web/build.sh
node test/web_node_check.mjs
