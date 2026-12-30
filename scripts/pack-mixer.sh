#!/usr/bin/env bash
# scripts/pack-mixer.sh <folder>  -- puts Mixer and Clips together: the signed WebMixer.lua and .ini, and webmixer/, the add-in with
# the page for the web server. Needs sh mixer/build.sh arm64. Signs with MPC_BIN, as build.sh does. build.txt is still missing after this, scripts/stamp-build.sh writes it.
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: pack-mixer.sh <folder>}
sh tools/minify-lua.sh mixer/WebMixer.lua > "$D/WebMixer.lua"
tr -d '\r' < mixer/WebMixer.ini.in > "$D/WebMixer.ini"
python3 tools/sign_script.py "${MPC_BIN:?set MPC_BIN to your own MPC binary}" "$D/WebMixer.lua" "$D/WebMixer.ini" > /dev/null
bash tools/check-ini.sh "$D/WebMixer.ini" noport
rm -rf "$D/webmixer"; mkdir -p "$D/webmixer"
cp mixer/addin.manifest mixer/remove.sh mixer/web/* tools/live-web-server/page/* LICENSE "$D/WebMixer.lua" "$D/WebMixer.ini" "$D/webmixer/"
cp tools/addin-installer/install.sh tools/addin-installer/uninstall.sh tools/addin-installer/addin-lib.sh "$D/webmixer/"
echo '{"type": "bridge", "arch": "aarch64"}' > "$D/webmixer/mpc-plugin.json"
sed -i 's/\r$//' "$D"/webmixer/*
cp mixer/build/arm64/live-web-mixer.so "$D/webmixer/"
