#!/usr/bin/env bash
# scripts/pack-addin.sh <folder>  -- puts the add-ins live-library/ and live-web-server/ into this folder. Needs
#   python tools/live-library/build.py  and  sh tools/live-web-server/build.sh arm64
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: pack-addin.sh <folder>}
rm -rf "$D/oxie16" "$D/live-library" "$D/live-web-server"; mkdir -p "$D/oxie16" "$D/live-library" "$D/live-web-server"
cp tools/live-library/addin.manifest tools/live-library/build/live-library.so "$D/live-library/"
cp tools/live-web-server/addin.manifest tools/live-web-server/live-web-server.conf tools/live-web-server/build/arm64/live-web-server tools/live-web-server/build/arm64/live-web-server.so "$D/live-web-server/"
for a in live-library live-web-server; do      # the installer of the add-ins is Sidekick's (the shared one of Open MPC)
    cp LICENSE "$D/$a/"
    cp tools/sidekick-addin/install.sh tools/sidekick-addin/uninstall.sh tools/sidekick-addin/addin-lib.sh "$D/$a/"
    echo '{"type": "bridge", "arch": "aarch64"}' > "$D/$a/mpc-plugin.json"
    for f in "$D/$a"/*; do case "$f" in */live-web-server|*.so) ;; *) sed -i 's/\r$//' "$f" ;; esac; done      # BusyBox ash chokes on CRLF
done
echo "moved = e16layout" > "$D/oxie16/web.conf"           # the address of the editor up to v1.9.3
