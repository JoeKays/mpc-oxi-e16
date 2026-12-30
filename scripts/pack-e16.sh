#!/usr/bin/env bash
# scripts/pack-e16.sh <folder>  -- puts the add-in oxi-e16/ together, with the signed OXIE16.lua and .ini that are in the folder already.
# Needs sh addin/build.sh arm64.
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: pack-e16.sh <folder>}
rm -rf "$D/oxi-e16"; mkdir -p "$D/oxi-e16"
cp addin/addin.manifest addin/remove.sh "$D/OXIE16.lua" "$D/OXIE16.ini" script/e16mixer.lua templates/default.json LICENSE "$D/oxi-e16/"
cp tools/addin-installer/install.sh tools/addin-installer/uninstall.sh tools/addin-installer/addin-lib.sh "$D/oxi-e16/"
echo '{"type": "bridge", "arch": "aarch64"}' > "$D/oxi-e16/mpc-plugin.json"
sed -i 's/\r$//' "$D"/oxi-e16/*
cp addin/build/arm64/oxi-e16.so "$D/oxi-e16/"
