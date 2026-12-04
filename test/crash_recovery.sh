#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
bin="${1:-$root/_build/native/release/build/cmd/main/main.exe}"
db="${2:-$root/_build/crash-db}"
out="${3:-$root/submission/evidence/crash-recovery.json}"
rm -rf "$db"
mkdir -p "$(dirname "$out")"
"$bin" ingest --db "$db" --points 100000 >/dev/null 2>&1 &
pid=$!
sleep 0.35
forced=false
if kill -0 "$pid" 2>/dev/null; then
  kill -9 "$pid"
  forced=true
fi
wait "$pid" 2>/dev/null || true
stats="$($bin stats --db "$db")"
samples="$(printf '%s' "$stats" | python -I -c 'import json,sys; print(json.load(sys.stdin)["stats"]["samples"])')"
if [[ "$samples" -le 0 ]]; then
  printf 'crash test recovered no samples\n' >&2
  exit 1
fi
"$bin" recover --db "$db" >/dev/null
after="$($bin stats --db "$db")"
after_samples="$(printf '%s' "$after" | python -I -c 'import json,sys; print(json.load(sys.stdin)["stats"]["samples"])')"
if [[ "$after_samples" != "$samples" ]]; then
  printf 'post-recovery sample count changed: %s -> %s\n' "$samples" "$after_samples" >&2
  exit 1
fi
printf '{"forced_termination":%s,"recovered_samples":%s,"post_recover_samples":%s,"passed":true}\n' "$forced" "$samples" "$after_samples" | tee "$out"
