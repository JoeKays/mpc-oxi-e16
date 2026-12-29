#!/usr/bin/env bash
# scripts/stamp-build.sh <pkg folder>  -- writes e16layout/build.txt and webmixer/build.txt: the version and the checksum of every file where it will be
# installed. The log page of the MPC (/log.html) compares them, so a half installed or mixed setup shows. Run it last.
set -euo pipefail
P=${1:?usage: stamp-build.sh <pkg folder>}
V="JoeKays - VST - Track Rec/VST/live-track-recorder-arm64.so"
sum() { printf '%s %s\n' "$(sha256sum "$1" | cut -d' ' -f1)" "$2"; }
{
    echo "$(git describe --tags --always 2>/dev/null || echo unknown)$(git diff --quiet --ignore-cr-at-eol HEAD -- src shared mixer editor tools scripts 2>/dev/null || echo ' + changes'), built $(date '+%Y-%m-%d %H:%M')"
    sum "$P/OXIE16.lua" "/nvme/MPC Documents/Devices/OXIE16/OXIE16.lua"
    sum "$P/WebMixer.lua" "/nvme/MPC Documents/Devices/WebMixer/WebMixer.lua"
    sum "$P/track-recorder/$V" "/nvme/VST2 Plugins/$V"
    for f in "$P"/live-library/* "$P"/live-web-server/* "$P"/e16layout/* "$P"/webmixer/* "$P"/oxi-e16/*; do
        f=${f#"$P/"}
        case "${f#*/}" in *.sh|*.manifest|mpc-plugin.json|live-web-server.conf|build.txt|LICENSE*) ;; *) sum "$P/$f" "/data/mpc-addins/$f" ;; esac
    done
    sum "$P/output-recorder/live-output-recorder.so" "/data/mpc-addins/live-output-recorder/live-output-recorder.so"
} > "$P/build.txt"
cp "$P/build.txt" "$P/webmixer/"; mv "$P/build.txt" "$P/e16layout/"
