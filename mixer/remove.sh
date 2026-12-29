#!/bin/sh
# remove.sh -- uninstall.sh runs it: takes the script out of the Devices folder of the MPC. Track templates there are yours, they stay.
for d in /nvme /storage /data/UserData /sdcard; do
    d="$WEBMIXER_TEST_ROOT$d/MPC Documents/Devices/WebMixer"
    [ -d "$d" ] || continue
    rm -f "$d/WebMixer.lua" "$d/WebMixer.ini" "$d/WebMixer.lua.new" "$d/WebMixer.ini.new"
    rmdir "$d" 2>/dev/null || echo "Your track templates are still in $d"
done
exit 0
