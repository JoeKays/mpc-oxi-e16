#!/usr/bin/env bash
# test_starter.sh -- the script comes into the Devices folder when the MPC starts, the MIDI port stays, and it goes with the add-in. Linux with gcc.
#   bash addin/test_starter.sh
set -u
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
bad=0; check() { local what="$1"; shift; if "$@"; then echo "PASS  $what"; else bad=1; echo "FAIL  $what"; fi; }
mkdir -p "$T/add" "$T/r/nvme/MPC Documents"; D="$T/r/nvme/MPC Documents/Devices/OXIE16"
gcc -shared -fPIC -fvisibility=hidden -O2 -Wall -Wextra -Wno-format-truncation "-DROOT=\"$T/r\"" -o "$T/add/oxi-e16.so" starter.c -ldl || exit 1
cp ../src/OXIE16.lua "$T/add/"; tr -d '\r' < ../src/OXIE16.ini.in | grep -v '^checksum=' > "$T/add/OXIE16.ini"
printf 'int main(void) { return 7; }\n' | gcc -x c - -o "$T/MPC"; cp "$T/MPC" "$T/other"
go() { LD_PRELOAD="$T/add/oxi-e16.so" "$T/$1" 2> "$T/log"; }
line() { grep -c "^$1\$" "$D/OXIE16.ini"; }
go other; check "another program goes on as before" test $? = 7 -a ! -e "$D"
go MPC; check "the MPC app goes on as before" test $? = 7
check "the script is there" cmp -s "$T/add/OXIE16.lua" "$D/OXIE16.lua"
check "and its ini" cmp -s "$T/add/OXIE16.ini" "$D/OXIE16.ini"
touch -d 2020-01-01 "$D"/*; go MPC; check "nothing is written again" test "$(date -r "$D/OXIE16.ini" +%Y)$(date -r "$D/OXIE16.lua" +%Y)" = 20202020 -a ! -s "$T/log"
# a signed one of the setup with another port, and Windows line ends
{ sed 's/^input=.*/input=My Port 1/; s/^output=.*/output=My Port 2/' "$T/add/OXIE16.ini"; echo checksum=abc; } | sed 's/$/\r/' > "$D/OXIE16.ini"; echo old > "$D/OXIE16.lua"
go MPC; check "the ports stay" test "$(line 'input=My Port 1')$(line 'output=My Port 2')" = 11
check "the checksum of the old script does not" test "$(line 'checksum=.*')" = 0
check "all else is the new one" test "$(grep -v put= "$D/OXIE16.ini")" = "$(grep -v put= "$T/add/OXIE16.ini")"
touch -d 2020-01-01 "$D"/*; go MPC; check "with own ports nothing is written again either" test "$(date -r "$D/OXIE16.ini" +%Y)" = 2020 -a ! -s "$T/log"
printf '[info]\ninput=\n' > "$D/OXIE16.ini"; go MPC; check "a broken one is repaired" cmp -s "$T/add/OXIE16.ini" "$D/OXIE16.ini"
check "nothing else is left there" test "$(ls "$D" | tr '\n' ' ')" = "OXIE16.ini OXIE16.lua "
echo x > "$D/mapping.json"; OXIE16_TEST_ROOT="$T/r" sh remove.sh > /dev/null; check "removed, the mapping stays" test "$(ls "$D")" = mapping.json
rm "$D/mapping.json"; OXIE16_TEST_ROOT="$T/r" sh remove.sh > /dev/null; check "without it the folder goes too" test ! -e "$D"
[ $bad = 0 ] && echo "starter: ok"; exit $bad
