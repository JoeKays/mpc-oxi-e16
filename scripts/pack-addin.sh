#!/usr/bin/env bash
# scripts/pack-addin.sh <folder>  -- puts the add-in oxie16 together: the library, the web server and the page. Needs
#   python tools/mpclib/build.py  and  sh tools/mpcweb/build.sh arm64
# build.txt is still missing after this, scripts/stamp-build.sh writes it.
set -euo pipefail
cd "$(dirname "$0")/.."
D=${1:?usage: pack-addin.sh <folder>}
rm -rf "$D"; mkdir -p "$D"
cp tools/mpclib/build/mpclib.so "$D/mpclib.so"
cp build/web/mpcweb.arm64 "$D/mpcweb"
cp tools/mpcweb/mpcweb.conf web/* tools/mpcweb/page/* "$D/"
# the installer of the add-ins is Sidekick's (the shared one of Open MPC)
cp tools/sidekick-addin/install.sh tools/sidekick-addin/uninstall.sh tools/sidekick-addin/addin-lib.sh "$D/"
echo '{"type": "bridge", "arch": "aarch64"}' > "$D/mpc-plugin.json"
cat > "$D/addin.manifest" <<EOF
ADDIN_ID=oxie16
ADDIN_NAME="OXIE16 Web Page and Library"
ADDIN_SO=mpclib.so
ADDIN_CONF=mpcweb.conf
ADDIN_FILES="mpcweb $(cd web && echo *) $(cd tools/mpcweb/page && echo *) build.txt"
ADDIN_WEB_PORT=8616
ADDIN_WEB_PATH=/oxie16/
EOF
# BusyBox ash chokes on CRLF, and the page is compared with the repository
for f in "$D"/*; do case "$f" in */mpcweb|*.so) ;; *) sed -i 's/\r$//' "$f" ;; esac; done
