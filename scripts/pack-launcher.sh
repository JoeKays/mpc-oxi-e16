#!/usr/bin/env bash
# scripts/pack-launcher.sh — assemble the MPC 3.11 Launcher installer package.
#
# Usage:  scripts/pack-launcher.sh
#
# Populates release/launcher/pkg/ with everything launch.sh installs:
#   pkg/OXIE16.lua + OXIE16.ini          signed controller pair
#   pkg/sidekick/                         Sidekick panel add-in
#   pkg/metering/                         OXIE16 Meter ALSA add-in
#   pkg/oxie16/                           oxie16bridge mode-sync add-in
#   pkg/meter-insert/                     OXIE16 Meter VST2 insert plugin
#   pkg/addin-restore-patch.sh            reboot persistence patch
#
# Prerequisites:
#   - build/trackmap/OXIE16.lua + .ini    (run: python scripts/build-meterinsert.py && tools/sign_script.py)
#   - tools/sidekick-addin/panel.so       (docker arm64 build)
#   - tools/metering/build-aarch64/meter.so
#   - tools/meterinsert/build/JoeKays - VST - OXIE16 Meter/
#   - tools/sidekick-addin/addin-restore-patch.sh
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"

LAUNCHER=release/launcher
rm -rf "$LAUNCHER"
mkdir -p "$LAUNCHER/pkg"
PKG="$LAUNCHER/pkg"

# copy the versioned launcher templates
cp scripts/launcher/launch.sh scripts/launcher/launcher.json scripts/launcher/README.md "$LAUNCHER/"

err=0
need() { [ -f "$1" ] || { echo "pack-launcher: MISSING $1" >&2; err=1; }; }

# --- signed controller pair
need build/trackmap/OXIE16.lua
need build/trackmap/OXIE16.ini
if grep -qi "checksum=PLACEHOLDER" build/trackmap/OXIE16.ini 2>/dev/null; then
    echo "pack-launcher: OXIE16.ini is unsigned (checksum=PLACEHOLDER)" >&2; err=1
fi

# --- sidekick panel add-in
need tools/sidekick-addin/panel.so
need tools/sidekick-addin/install.sh

# --- metering ALSA add-in
need tools/metering/build-aarch64/meter.so
need tools/metering/install.sh

# --- oxie16bridge mode-sync
need tools/oxie16bridge.so
need build/web/oxie16web.arm64           # sh tools/web/build.sh arm64
need tools/mpclib/build/mpclib.so        # python tools/mpclib/build.py

# --- VST2 meter insert
VSTDIR="tools/meterinsert/build/JoeKays - VST - OXIE16 Meter"
need "$VSTDIR/VST/oxie16-meter-arm64.so"

# --- addin-restore
need tools/sidekick-addin/addin-restore-patch.sh

[ "$err" = 0 ] || { echo "pack-launcher: aborting — fix the missing files above" >&2; exit 1; }

# 1. signed controller pair
cp build/trackmap/OXIE16.lua build/trackmap/OXIE16.ini "$PKG/"

# 2. sidekick panel add-in
mkdir -p "$PKG/sidekick"
cp tools/sidekick-addin/panel.so \
   tools/sidekick-addin/sidekick.conf \
   tools/sidekick-addin/addin.manifest \
   tools/sidekick-addin/mpc-plugin.json \
   tools/sidekick-addin/install.sh \
   tools/sidekick-addin/uninstall.sh \
   tools/sidekick-addin/addin-lib.sh \
   "$PKG/sidekick/"

# 3. metering ALSA add-in
mkdir -p "$PKG/metering"
cp tools/metering/build-aarch64/meter.so \
   tools/metering/addin.manifest \
   tools/metering/mpc-plugin.json \
   tools/metering/install.sh \
   tools/metering/uninstall.sh \
   tools/metering/addin-lib.sh \
   "$PKG/metering/"

# 4. oxie16bridge mode-sync add-in
mkdir -p "$PKG/oxie16"
cp tools/oxie16bridge.so "$PKG/oxie16/oxie16bridge.so"
cp build/web/oxie16web.arm64 "$PKG/oxie16/oxie16web"
cp tools/mpclib/build/mpclib.so "$PKG/oxie16/mpclib.so"
# the oxie16 addin needs its own manifest; the installer is sidekick's
cat > "$PKG/oxie16/addin.manifest" <<'EOF'
ADDIN_ID=oxie16
ADDIN_NAME="OXIE16 Mode Bridge"
ADDIN_SO=oxie16bridge.so
ADDIN_CONF=
ADDIN_FILES="oxie16web mpclib.so build.txt"
EOF
cat > "$PKG/oxie16/mpc-plugin.json" <<'EOF'
{"type": "bridge", "arch": "aarch64"}
EOF
cp tools/sidekick-addin/install.sh tools/sidekick-addin/uninstall.sh "$PKG/oxie16/"
cp tools/sidekick-addin/addin-lib.sh "$PKG/oxie16/"

# 5. VST2 meter insert plugin
mkdir -p "$PKG/meter-insert"
cp -r "$VSTDIR" "$PKG/meter-insert/"

# 6. addin-restore patch
cp tools/sidekick-addin/addin-restore-patch.sh "$PKG/"

# BusyBox ash chokes on CRLF: a Windows checkout must not leak into the package
find "$LAUNCHER" -type f \( -name '*.sh' -o -name '*.manifest' -o -name '*.conf' -o -name '*.json' \) \
  -exec sed -i 's/\r$//' {} +
bash scripts/stamp-build.sh "$PKG"

echo "pack-launcher: pkg/ assembled at $PKG"
echo "  controller pair:  $(sha256sum "$PKG/OXIE16.lua" | cut -c1-16)…"
echo "  sidekick:         $(sha256sum "$PKG/sidekick/panel.so" | cut -c1-16)…"
echo "  metering:         $(sha256sum "$PKG/metering/meter.so" | cut -c1-16)…"
echo "  oxie16bridge:     $(sha256sum "$PKG/oxie16/oxie16bridge.so" | cut -c1-16)…"
echo "  meter-insert:     $(sha256sum "$PKG/meter-insert/JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so" | cut -c1-16)…"
echo "  addin-restore:    present"
