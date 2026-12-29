#!/usr/bin/env bash
# scripts/stamp-build.sh <pkg folder>  -- writes oxie16/build.txt and webmixer/build.txt: the version and the checksum of every file where it will be
# installed. The log page of the MPC (/log.html) compares them, so a half installed or mixed setup shows. Run it last.
set -euo pipefail
P=${1:?usage: stamp-build.sh <pkg folder>}
V="JoeKays - VST - OXIE16 Meter/VST/oxie16-meter-arm64.so"
sum() { printf '%s %s\n' "$(sha256sum "$1" | cut -d' ' -f1)" "$2"; }
{
    echo "$(git describe --tags --always 2>/dev/null || echo unknown)$(git diff --quiet --ignore-cr-at-eol HEAD -- src shared mixer tools web scripts 2>/dev/null || echo ' + changes'), built $(date '+%Y-%m-%d %H:%M')"
    sum "$P/OXIE16.lua" "/nvme/MPC Documents/Devices/OXIE16/OXIE16.lua"
    sum "$P/WebMixer.lua" "/nvme/MPC Documents/Devices/WebMixer/WebMixer.lua"
    sum "$P/meter-insert/$V" "/nvme/VST2 Plugins/$V"
    for f in "$P"/oxie16/* "$P"/webmixer/*; do
        f=${f#"$P/"}
        case "${f#*/}" in *.sh|*.manifest|mpc-plugin.json|mpcweb.conf|build.txt|LICENSE*) ;; *) sum "$P/$f" "/data/mpc-addins/$f" ;; esac
    done
    sum "$P/metering/meter.so" "/data/mpc-addins/oxie16-meter/meter.so"
} > "$P/oxie16/build.txt"
cp "$P/oxie16/build.txt" "$P/webmixer/build.txt"
