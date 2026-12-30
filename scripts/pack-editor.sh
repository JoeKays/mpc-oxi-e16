#!/usr/bin/env bash
# scripts/pack-editor.sh <folder>  -- puts the layout editor together: e16layout/, an add-in with a page for the web server. Needs sh editor/build.sh arm64. It has no script of its
# own, OXIE16.lua sends it the picture of the E16. build.txt is still missing after this, scripts/stamp-build.sh writes it.
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: pack-editor.sh <folder>}
rm -rf "$D/e16layout"; mkdir -p "$D/e16layout"
cp editor/addin.manifest editor/remove.sh editor/web/* tools/live-web-server/page/* LICENSE "$D/e16layout/"
cp tools/addin-installer/install.sh tools/addin-installer/uninstall.sh tools/addin-installer/addin-lib.sh "$D/e16layout/"
echo '{"type": "bridge", "arch": "aarch64"}' > "$D/e16layout/mpc-plugin.json"
sed -i 's/\r$//' "$D"/e16layout/*
cp editor/build/arm64/live-web-e16.so "$D/e16layout/"
