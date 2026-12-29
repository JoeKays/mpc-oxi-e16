#!/bin/sh
# Build the deployable controller script into build/:
#   build/OXIE16.lua — minified artifact (comments/indentation stripped)
#   build/OXIE16.ini — signed ini; its checksum covers the artifact
# The checksum is sha256(lua_bytes || salt); the salt is read from the owner's own
# MPC binary at run time. Set MPC_BIN to your own MPC binary (see CONTRIBUTING.md).
set -eu
cd "$(dirname "$0")"
: "${MPC_BIN:?set MPC_BIN to your own MPC binary (see CONTRIBUTING.md)}"
mkdir -p build
./tools/minify-lua.sh src/OXIE16.lua > build/OXIE16.lua
if command -v luac5.4 >/dev/null 2>&1; then
	luac5.4 -p build/OXIE16.lua
else
	echo "build.sh: warning: luac5.4 not found; skipped the syntax check" >&2
fi
cp src/OXIE16.ini.in build/OXIE16.ini
python3 ./tools/sign_script.py "$MPC_BIN" build/OXIE16.lua build/OXIE16.ini >/dev/null
./tools/check-ini.sh src/OXIE16.ini.in template
./tools/check-ini.sh build/OXIE16.ini artifact
MPC_BIN=$(realpath "$MPC_BIN") bash scripts/spare-script.sh build
wc -c build/OXIE16.lua src/OXIE16.lua | sed '$d'
grep '^checksum=' build/OXIE16.ini
