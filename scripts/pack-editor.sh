#!/usr/bin/env bash
# scripts/pack-editor.sh <folder>  -- puts the layout editor together: e16layout/, a page for the web server. It has no script of its
# own, OXIE16.lua sends it the picture of the E16. build.txt is still missing after this, scripts/stamp-build.sh writes it.
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: pack-editor.sh <folder>}
rm -rf "$D/e16layout"; mkdir -p "$D/e16layout"
cp editor/addin.manifest editor/web/* tools/live-web-server/page/* "$D/e16layout/"
sed -i 's/\r$//' "$D"/e16layout/*
