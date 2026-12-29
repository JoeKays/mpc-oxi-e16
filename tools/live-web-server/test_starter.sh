#!/usr/bin/env bash
# test_starter.sh -- the library starts the server in the MPC app and in no other process. Linux, after build.sh.
#   bash test_starter.sh
set -u
cd "$(dirname "$0")"; B=$PWD/build
T=$(mktemp -d); trap 'pkill -f "^$T/add/live-web-server" 2>/dev/null; rm -rf "$T"' EXIT
bad=0; check() { local what="$1"; shift; if "$@"; then echo "PASS  $what"; else bad=1; echo "FAIL  $what"; fi; }
mkdir "$T/add"; cp "$B/live-web-server.so" "$B/live-web-server" "$T/add/"; echo "bind=127.0.0.1" > "$T/add/live-web-server.conf"
printf 'int main(void) { return 7; }\n' | gcc -x c - -o "$T/MPC"; cp "$T/MPC" "$T/other"
runs() { pgrep -fc "^$T/add/live-web-server"; }
LD_PRELOAD="$T/add/live-web-server.so" "$T/other"; check "another program goes on as before" test $? = 7
sleep 0.3; check "and starts no server" test "$(runs)" = 0
LD_PRELOAD="$T/add/live-web-server.so" "$T/MPC"; check "the MPC app goes on as before" test $? = 7
sleep 0.3; check "and the server runs" test "$(runs)" = 1
check "without the add-ins of the MPC" sh -c "! tr '\0' '\n' < /proc/$(pgrep -f "^$T/add/live-web-server")/environ | grep -q LD_PRELOAD"
check "it answers" sh -c 'curl -s http://127.0.0.1:8616/api/info | grep -q "\"api\":1"'
LD_PRELOAD="$T/add/live-web-server.so" "$T/MPC"; sleep 0.3; check "a second start changes nothing" test "$(runs)" = 1
pkill -f "^$T/add/live-web-server"; rm "$T/add/live-web-server"
LD_PRELOAD="$T/add/live-web-server.so" "$T/MPC"; check "without the program the MPC starts all the same" test $? = 7
[ $bad = 0 ] && echo "starter: ok"; exit $bad
