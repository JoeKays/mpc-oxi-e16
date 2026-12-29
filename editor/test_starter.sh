#!/usr/bin/env bash
# test_starter.sh -- the folder for the mapping is there when the MPC has started. Linux with gcc.
#   bash test_starter.sh
set -u
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
bad=0; check() { local what="$1"; shift; if "$@"; then echo "PASS  $what"; else bad=1; echo "FAIL  $what"; fi; }
D="$T/r/nvme/MPC Documents"; O="$D/Devices/OXIE16"; mkdir -p "$D"
gcc -shared -fPIC -fvisibility=hidden -O2 -Wall -Wextra "-DROOT=\"$T/r\"" -o "$T/x.so" starter.c || exit 1
printf 'int main(void) { return 7; }\n' | gcc -x c - -o "$T/MPC"; cp "$T/MPC" "$T/other"
go() { LD_PRELOAD="$T/x.so" "$T/$1"; }
go other; check "another program goes on as before" test $? = 7 -a ! -e "$D/Devices"
go MPC; check "the MPC app goes on as before" test $? = 7
check "the folder is there" test -d "$O"
check "it is the one in web.conf" grep -q "^file mapping = ${O#"$T/r"}/mapping.json " web/web.conf
E16LAYOUT_TEST_ROOT="$T/r" sh remove.sh; check "empty, it goes with the add-in" test ! -e "$O"
go MPC; echo x > "$O/mapping.json"; go MPC; E16LAYOUT_TEST_ROOT="$T/r" sh remove.sh; check "a mapping stays" grep -qx x "$O/mapping.json"
rm -rf "$T/r"; go MPC; check "without the folder of the MPC it starts all the same" test $? = 7 -a ! -e "$T/r"
[ $bad = 0 ] && echo "starter: ok"; exit $bad
