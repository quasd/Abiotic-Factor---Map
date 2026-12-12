#!/usr/bin/env bash
# Run offline tests (Lua 5.4; UE4SS API is mocked).
set -euo pipefail
cd "$(dirname "$0")/.."
for t in tests/test_*.lua; do lua5.4 "$t"; done
luac -p mod/AbioticMap/Scripts/*.lua && echo "luac syntax: OK"
bash -n install.sh && echo "install.sh syntax: OK"
