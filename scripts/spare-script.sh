#!/usr/bin/env bash
# scripts/spare-script.sh <folder>  -- makes OXIE16Web.lua and .ini next to the OXIE16.lua in this folder: the same script for the
# web page without an E16 ("THE SPARE" in src/OXIE16.lua). Signs it with MPC_BIN, as build.sh does.
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: spare-script.sh <folder with OXIE16.lua>}
[ "$(grep -c '^local NAME = "OXIE16"$' "$D/OXIE16.lua")" = 1 ] || { echo "spare-script: no NAME line in $D/OXIE16.lua" >&2; exit 1; }
sed 's/^local NAME = "OXIE16"$/local NAME = "OXIE16Web"/' "$D/OXIE16.lua" > "$D/OXIE16Web.lua"
tr -d '\r' < src/OXIE16Web.ini.in > "$D/OXIE16Web.ini"
python3 tools/sign_script.py "${MPC_BIN:?set MPC_BIN to your own MPC binary}" "$D/OXIE16Web.lua" "$D/OXIE16Web.ini" > /dev/null
bash tools/check-ini.sh "$D/OXIE16Web.ini" noport
