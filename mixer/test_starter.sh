#!/usr/bin/env bash
# test_starter.sh -- the script comes into the Devices folder when the MPC starts, and goes with the add-in. Linux with gcc.
#   bash test_starter.sh
set -u
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
bad=0; check() { local what="$1"; shift; if "$@"; then echo "PASS  $what"; else bad=1; echo "FAIL  $what"; fi; }
mkdir -p "$T/add" "$T/r/nvme/MPC Documents" "$T/r/sdcard/MPC Documents"; D="$T/r/nvme/MPC Documents/Devices/WebMixer"
gcc -shared -fPIC -fvisibility=hidden -O2 -Wall -Wextra -Wno-format-truncation "-DROOT=\"$T/r\"" -o "$T/add/live-web-mixer.so" starter.c -ldl || exit 1
cp WebMixer.lua "$T/add/"; echo "[info]" > "$T/add/WebMixer.ini"
printf 'int main(void) { return 7; }\n' | gcc -x c - -o "$T/MPC"; cp "$T/MPC" "$T/other"
go() { LD_PRELOAD="$T/add/live-web-mixer.so" "$T/$1" 2> "$T/log"; }
go other; check "another program goes on as before" test $? = 7
check "and copies nothing" test ! -e "$T/r/nvme/MPC Documents/Devices"
go MPC; check "the MPC app goes on as before" test $? = 7
check "the script is there" cmp -s WebMixer.lua "$D/WebMixer.lua"
check "and its ini" cmp -s "$T/add/WebMixer.ini" "$D/WebMixer.ini"
check "only on the first drive" test ! -e "$T/r/sdcard/MPC Documents/Devices"
touch -d 2020-01-01 "$D/WebMixer.lua"; go MPC
check "the same script is not written again" test "$(date -r "$D/WebMixer.lua" +%Y)" = 2020 -a ! -s "$T/log"
echo "-- new" >> "$T/add/WebMixer.lua"; go MPC; check "a new version is" cmp -s "$T/add/WebMixer.lua" "$D/WebMixer.lua"
head -c 5000 WebMixer.lua > "$D/WebMixer.lua"; go MPC; check "half a script is repaired" cmp -s "$T/add/WebMixer.lua" "$D/WebMixer.lua"
check "nothing else is left there" test "$(ls "$D" | tr '\n' ' ')" = "WebMixer.ini WebMixer.lua "
echo x > "$D/track-template.xtp"; WEBMIXER_TEST_ROOT="$T/r" sh remove.sh > /dev/null
check "removed, the templates stay" test "$(ls "$D")" = track-template.xtp
rm "$D/track-template.xtp"; WEBMIXER_TEST_ROOT="$T/r" sh remove.sh > /dev/null; check "without them the folder goes too" test ! -e "$D"
rm -rf "$T/r"; go MPC; check "without the folder of the MPC it starts all the same" test $? = 7
[ $bad = 0 ] && echo "starter: ok"; exit $bad
