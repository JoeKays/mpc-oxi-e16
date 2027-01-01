#!/bin/sh
# sh addin/package.sh <version>: builds the add-in and makes the zip for the OpenMPC catalog in build/catalog/.
# The script in it has no checksum, so the MPC needs Unverified Controller Scripts. MPC_VST = a checkout of open-mpc/mpc-vst-plugins.
set -e
cd "$(dirname "$0")/.."
V=${1:?version}; : "${MPC_VST:?a checkout of open-mpc/mpc-vst-plugins}"
grep -q "^ADDIN_VERSION=$V\$" addin/addin.manifest || { echo "error: addin/addin.manifest has another version than $V" >&2; exit 1; }
sh addin/build.sh arm64
O=build/catalog; P=$O/package; rm -rf "$O"; mkdir -p "$P"
cp addin/addin.manifest addin/remove.sh addin/build/arm64/oxi-e16.so LICENSE src/OXIE16.lua script/e16mixer.lua templates/default.json "$P/"
grep -v '^checksum=' src/OXIE16.ini.in > "$P/OXIE16.ini"
sed -i 's/\r$//' "$P/addin.manifest" "$P/remove.sh" "$P/LICENSE" "$P/OXIE16.lua" "$P/OXIE16.ini" "$P/e16mixer.lua" "$P/default.json"
python3 "$MPC_VST/tools/release_addin.py" --dir "$P" --version "$V" --repo JoeKays/mpc-oxi-e16 --license MIT -o "$O" \
    --depends "live-library>=0.3.3" \
    --about "The OXI E16 with the e16-launcher firmware as a controller for the mixer and the Q-Links of the MPC, with names and values on its display." \
    --requires "An OXI E16 with the e16-launcher firmware and e16mixer.lua of the same version on it. An MPC with 64-bit software (Gen2); tested on the MPC Live III with MPC OS 3.11. Unverified Controller Scripts on (Preferences, Enhancements)"
python3 "$MPC_VST/tools/catalog_check.py" "$O"/*.zip --catalog --expect-id oxi-e16 --expect-repo JoeKays/mpc-oxi-e16
