#!/usr/bin/env bash
# scripts/pack-parts.sh <folder>  -- puts the parts that are projects of their own into this folder, as their releases have them (scripts/get-parts.py
# fetches those first): live-library/, live-web-server/, e16layout/, output-recorder/ and track-recorder/, and the old address of the editor, oxie16/.
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: pack-parts.sh <folder>}; B=build/parts
python3 scripts/get-parts.py
for a in live-library live-web-server e16layout output-recorder; do
    rm -rf "${D:?}/$a"; cp -r $B/$a/package "$D/$a"
    rm "$D/$a/INSTALL.md" "$D/$a/SHA256SUMS"            # about a zip that is installed alone
done
rm -rf "$D/track-recorder"; cp -r $B/track-recorder/package/portable "$D/track-recorder"
rm -rf "$D/oxie16"; mkdir -p "$D/oxie16"; echo "moved = e16layout" > "$D/oxie16/web.conf"           # the address of the editor up to v1.9.3
