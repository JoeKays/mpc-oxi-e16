#!/bin/sh
# remove.sh -- uninstall.sh runs it: takes the script out of the Devices folder of the MPC. Your mapping and Q-Link layouts there stay.
for d in /nvme /storage /data/UserData /sdcard; do
    d="$OXIE16_TEST_ROOT$d/MPC Documents/Devices/OXIE16"
    [ -d "$d" ] || continue
    rm -f "$d/OXIE16.lua" "$d/OXIE16.ini" "$d/OXIE16.lua.new" "$d/OXIE16.ini.new" "$d/OXIE16.ini.mix"
    rmdir "$d" 2>/dev/null || echo "Your own files are still in $d"
done
exit 0
