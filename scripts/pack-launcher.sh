#!/usr/bin/env bash
# scripts/pack-launcher.sh — assemble the MPC 3.11 Launcher installer package.
#
# Usage:  scripts/pack-launcher.sh
#
# Populates release/launcher/pkg/ with everything launch.sh installs:
#   pkg/OXIE16.lua + OXIE16.ini     signed controller pair, from build/trackmap/ (tools/sign_script.py)
#   pkg/oxi-e16/                    the E16 script as an add-in (scripts/pack-e16.sh, needs sh addin/build.sh arm64)
#   pkg/live-library/, live-web-server/, e16layout/, output-recorder/, track-recorder/
#                                   projects of their own, as their releases have them (scripts/pack-parts.sh)
#   pkg/oxie16/                     the old address of the editor
#   pkg/addin-restore-patch.sh      reboot persistence patch
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

LAUNCHER=release/launcher
rm -rf "$LAUNCHER"
mkdir -p "$LAUNCHER/pkg"
PKG="$LAUNCHER/pkg"

# copy the versioned launcher templates
cp scripts/launcher/launch.sh scripts/launcher/launcher.json scripts/launcher/README.md "$LAUNCHER/"

err=0
for f in build/trackmap/OXIE16.lua build/trackmap/OXIE16.ini addin/build/arm64/oxi-e16.so; do
    [ -f "$f" ] || { echo "pack-launcher: MISSING $f" >&2; err=1; }
done
if grep -qi "checksum=PLACEHOLDER" build/trackmap/OXIE16.ini 2>/dev/null; then
    echo "pack-launcher: OXIE16.ini is unsigned (checksum=PLACEHOLDER)" >&2; err=1
fi
[ "$err" = 0 ] || { echo "pack-launcher: aborting - fix the files above" >&2; exit 1; }

cp build/trackmap/OXIE16.lua build/trackmap/OXIE16.ini tools/addin-installer/addin-restore-patch.sh "$PKG/"
bash scripts/pack-parts.sh "$PKG"
bash scripts/pack-e16.sh "$PKG"

# BusyBox ash chokes on CRLF: a Windows checkout must not leak into the package
find "$LAUNCHER" -type f \( -name '*.sh' -o -name '*.manifest' -o -name '*.conf' -o -name '*.json' \) \
  -exec sed -i 's/\r$//' {} +
bash scripts/stamp-build.sh "$PKG"

echo "pack-launcher: pkg/ assembled at $PKG"
sed -n "1,99p" "$PKG/e16layout/build.txt"
