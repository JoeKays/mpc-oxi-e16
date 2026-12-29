#!/usr/bin/env bash
# scripts/pack-addin.sh <folder>  -- puts the add-in oxie16 together: the library and the web server. Needs
#   python tools/mpclib/build.py  and  sh tools/mpcweb/build.sh arm64
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: pack-addin.sh <folder>}
rm -rf "$D"; mkdir -p "$D"
cp tools/mpclib/build/mpclib.so "$D/mpclib.so"
cp build/web/mpcweb.arm64 "$D/mpcweb"
cp tools/mpcweb/mpcweb.conf "$D/"
echo "moved = e16layout" > "$D/web.conf"           # the editor was here once
# the installer of the add-ins is Sidekick's (the shared one of Open MPC)
cp tools/sidekick-addin/install.sh tools/sidekick-addin/uninstall.sh tools/sidekick-addin/addin-lib.sh "$D/"
echo '{"type": "bridge", "arch": "aarch64"}' > "$D/mpc-plugin.json"
cat > "$D/addin.manifest" <<EOF
ADDIN_ID=oxie16
ADDIN_NAME="OXIE16 Library and Web Server"
ADDIN_SO=mpclib.so
ADDIN_CONF=mpcweb.conf
ADDIN_FILES="mpcweb web.conf"
EOF
# BusyBox ash chokes on CRLF
for f in "$D"/*; do case "$f" in */mpcweb|*.so) ;; *) sed -i 's/\r$//' "$f" ;; esac; done
