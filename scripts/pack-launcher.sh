#!/usr/bin/env bash
# scripts/pack-launcher.sh — assemble the MPC 3.11 Launcher installer package.
#
# Usage:  scripts/pack-launcher.sh
#
# Populates release/launcher/pkg/ with everything launch.sh installs:
#   pkg/OXIE16.lua + OXIE16.ini          signed controller pair
#   pkg/WebMixer.lua + .ini, webmixer/     mixer and clips: signed script and page
#   pkg/sidekick/                         Sidekick panel add-in
#   pkg/output-recorder/                         Live Output Recorder
#   pkg/live-library/, live-web-server/   library and web server (scripts/pack-addin.sh)
#   pkg/oxie16/                           the old address of the editor
#   pkg/oxi-e16/                          the E16 script as an add-in (scripts/pack-e16.sh)
#   pkg/e16layout/                        layout editor (scripts/pack-editor.sh)
#   pkg/track-recorder/                     Live Track Recorder VST2 insert plugin
#   pkg/addin-restore-patch.sh            reboot persistence patch
#
# Prerequisites:
#   - build/trackmap/OXIE16.lua + .ini    (run: python scripts/build-track-recorder.py && tools/sign_script.py)
#   - tools/sidekick-addin/panel.so       (docker arm64 build)
#   - output-recorder/build-aarch64/live-output-recorder.so
#   - track-recorder/build/JoeKays - VST - Track Rec/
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

# --- mixer and clips
need build/trackmap/WebMixer.lua          # MPC_BIN=... bash scripts/pack-mixer.sh build/trackmap
need build/trackmap/WebMixer.ini
need build/trackmap/webmixer/web.conf
need mixer/build/arm64/live-web-mixer.so      # sh mixer/build.sh arm64, before pack-mixer.sh
need editor/build/arm64/live-web-e16.so       # sh editor/build.sh arm64
need addin/build/arm64/oxi-e16.so             # sh addin/build.sh arm64

# --- sidekick panel add-in
need tools/sidekick-addin/panel.so
need tools/sidekick-addin/install.sh

# --- metering ALSA add-in
need output-recorder/build-aarch64/live-output-recorder.so
need output-recorder/install.sh

# --- library and web server
need tools/live-web-server/build/arm64/live-web-server      # sh tools/live-web-server/build.sh arm64
need tools/live-library/build/live-library.so             # python tools/live-library/build.py

# --- VST2 meter insert
VSTDIR="track-recorder/build/JoeKays - VST - Track Rec"
need "$VSTDIR/VST/live-track-recorder-arm64.so"

# --- addin-restore
need tools/sidekick-addin/addin-restore-patch.sh

[ "$err" = 0 ] || { echo "pack-launcher: aborting — fix the missing files above" >&2; exit 1; }

# 1. signed controller pair
cp build/trackmap/OXIE16.lua build/trackmap/OXIE16.ini build/trackmap/WebMixer.lua build/trackmap/WebMixer.ini "$PKG/"
cp -r build/trackmap/webmixer "$PKG/"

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
mkdir -p "$PKG/output-recorder"
cp output-recorder/build-aarch64/live-output-recorder.so \
   output-recorder/addin.manifest \
   output-recorder/mpc-plugin.json \
   output-recorder/install.sh \
   output-recorder/uninstall.sh \
   output-recorder/addin-lib.sh \
   "$PKG/output-recorder/"

# 4. library and web server, layout editor
bash scripts/pack-addin.sh "$PKG"
bash scripts/pack-editor.sh "$PKG"
bash scripts/pack-e16.sh "$PKG"

# 5. VST2 meter insert plugin
mkdir -p "$PKG/track-recorder"
cp -r "$VSTDIR" "$PKG/track-recorder/"

# 6. addin-restore patch
cp tools/sidekick-addin/addin-restore-patch.sh "$PKG/"

# BusyBox ash chokes on CRLF: a Windows checkout must not leak into the package
find "$LAUNCHER" -type f \( -name '*.sh' -o -name '*.manifest' -o -name '*.conf' -o -name '*.json' \) \
  -exec sed -i 's/\r$//' {} +
bash scripts/stamp-build.sh "$PKG"

echo "pack-launcher: pkg/ assembled at $PKG"
echo "  controller pair:  $(sha256sum "$PKG/OXIE16.lua" | cut -c1-16)…"
echo "  sidekick:         $(sha256sum "$PKG/sidekick/panel.so" | cut -c1-16)…"
echo "  metering:         $(sha256sum "$PKG/output-recorder/live-output-recorder.so" | cut -c1-16)…"
echo "  library, server:  $(sha256sum "$PKG/live-library/live-library.so" | cut -c1-16) $(sha256sum "$PKG/live-web-server/live-web-server" | cut -c1-16)"
echo "  track-recorder:     $(sha256sum "$PKG/track-recorder/JoeKays - VST - Track Rec/VST/live-track-recorder-arm64.so" | cut -c1-16)…"
echo "  addin-restore:    present"
