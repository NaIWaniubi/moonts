#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
moon build --target wasm --release src/web
cp _build/wasm/release/build/src/web/web.wasm web/main.wasm
cp LICENSE web/LICENSE-APACHE-2.0.txt
cp NOTICE web/NOTICE
cp THIRD_PARTY_NOTICES.md web/THIRD_PARTY_NOTICES.md
node scripts/check_third_party.mjs
printf 'staged web/main.wasm (%s bytes) with license notices\n' "$(wc -c < web/main.wasm)"
