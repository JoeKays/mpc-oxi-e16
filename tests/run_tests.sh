#!/usr/bin/env bash
# tests/run_tests.sh — the offline test suite, as CI runs it.
# Layer 1: scripts/check-balance.sh      (block balance, the flash gate)
# Layer 2: tests/static_check.py          (contracts, always runnable)
# Layer 3: tests/test_mpc.lua, test_e16.lua (behaviour through mocked APIs)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
lua="${LUA:-lua5.4}"

command -v "$lua" >/dev/null 2>&1 || {
  echo "no Lua interpreter found (tried: $lua). Install lua5.4 (the scripts use 5.3+ integer/bitwise syntax)." >&2
  exit 1
}

bash "$root/scripts/check-balance.sh" "$root/src/OXIE16.lua" "$root/mixer/WebMixer.lua" "$root/script/e16mixer.lua"
"$lua" "$here/test_mpc.lua"
"$lua" "$here/test_e16.lua"
"$lua" "$here/test_mapped.lua"
"$lua" "$here/test_mixer.lua"
"$lua" "$here/test_ask.lua"
python3 "$here/static_check.py" "$root/src/OXIE16.lua" "$root/mixer/WebMixer.lua" "$root/script/e16mixer.lua"

echo "ALL TEST LAYERS PASSED"
