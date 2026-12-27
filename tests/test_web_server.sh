#!/usr/bin/env bash
# tests/test_web_server.sh -- the editor's web server, started by a real Lua through the bridge, as on the MPC.
#   bash tests/test_web_server.sh      (needs gcc, lua5.4, curl)
set -u
cd "$(dirname "$0")/.."
T=$(mktemp -d); pass=0; bad=0; P=8616; U=http://127.0.0.1:$P
if curl -s -o /dev/null --max-time 1 $U/; then echo "port $P is in use here, cannot test"; exit 1; fi
finish() { pkill -f "$T/oxie16web" 2>/dev/null; rm -rf "$T"; }
trap finish EXIT
check() { local what="$1"; shift; if "$@"; then pass=$((pass+1)); echo "PASS  $what"; else bad=$((bad+1)); echo "FAIL  $what"; fi; }
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$@"; }
is() { [ "$1" = "$2" ] || { echo "      got [$1], expected [$2]"; return 1; }; }

sh tools/web/build.sh && cp build/web/oxie16web "$T/" && gcc -shared -fPIC -O2 -Wall -Wextra -o "$T/bridge.so" tools/oxie16bridge.c || exit 1
cat > "$T/b.lua" <<'EOF'
local T = arg[1]
local live = assert(package.loadlib(T .. "/bridge.so", "oxie16_live"))
if arg[2] == "start" then
  local web = assert(package.loadlib(T .. "/bridge.so", "oxie16_web"))
  local keep = io.open(T .. "/bridge.so")                 -- an open file the server must not inherit
  io.write(select(3, web(T .. "/" .. (arg[3] or "oxie16web"), T .. "/d", 987654321)))
else
  local text = arg[2]
  if arg[3] then text = text:rep(tonumber(arg[3])) end
  io.write(tostring(select(3, live(T .. "/d", text, 0))))
end
EOF
b() { lua5.4 "$T/b.lua" "$T" "$@"; }

check "a missing program is reported, nothing breaks" is "$(b start nothere)" 1002
check "the picture is written without a server too" is "$(b '{"n":0}')" 0
check "started" is "$(LD_PRELOAD= b start 2>/dev/null)" 0
sleep 0.3
check "a second one notices the first" is "$(b start 2>/dev/null)" 3
check "exactly one runs" is "$(pgrep -fc "$T/oxie16web")" 1
PID=$(pgrep -f "$T/oxie16web")
check "it holds no foreign files" is "$(ls -l /proc/$PID/fd | grep -c bridge.so)" 0
check "the editor" is "$(code $U/)" 200
for f in web/*.*; do check "same $f" cmp -s <(tr -d '\r' < "$f") <(curl -s "$U/$(basename "$f")"); done
check "no other files" is "$(code --path-as-is $U/../../etc/passwd)" 404
check "nor encoded ones" is "$(code $U/..%2f..%2fetc%2fpasswd)" 404
check "nothing can be written" is "$(code -X POST -d x $U/api/live)" 405
check "info" is "$(curl -s $U/api/info)" '{"app":"oxie16","api":1}'
check "a public name pointing here is refused" is "$(code -H 'Host: evil.example.com' $U/api/live)" 403
check "the MPC's address is fine" is "$(code -H 'Host: 192.168.1.20:8616' $U/api/live)" 200
cors() { curl -s -D - -o /dev/null -H "Origin: $1" $U/api/live | tr -d '\r' | grep -i '^access-control-allow-origin' | cut -d' ' -f2; }
check "the editor on this computer may read" is "$(cors http://localhost:8616)" http://localhost:8616
check "a web page may not" is "$(cors https://example.com)" ""
check "nor one with a similar name" is "$(cors http://localhost.example.com)" ""
check "nobody watches" is "$(b '')" 0
curl -sN --max-time 4 $U/api/events > "$T/ev" & CP=$!
sleep 0.4
check "somebody watches" is "$(b '')" 1
b '{"n":1}' >/dev/null; sleep 0.2; b '{"n":2}' >/dev/null; sleep 0.2
b x 30000 >/dev/null; sleep 0.2
kill $CP; wait $CP 2>/dev/null
check "the stream carries every picture" is "$(grep -o '^data: {"n":.}' "$T/ev" | tr -d '\n')" 'data: {"n":0}data: {"n":1}data: {"n":2}'
check "a big one arrives whole" is "$(grep '^data: x' "$T/ev" | tr -d '\n' | wc -c)" 30006
sleep 1.2
check "nobody watches any more" is "$(b '')" 0
for i in $(seq 40); do (exec 3<>/dev/tcp/127.0.0.1/$P; sleep 0.5) 2>/dev/null & done; sleep 1.5; wait
check "survives a crowd of silent visitors" is "$(code $U/)" 200
printf 'GARBAGE\r\n\r\n' | timeout 1 bash -c "exec 3<>/dev/tcp/127.0.0.1/$P; cat >&3" ; head -c 9000 /dev/zero | tr '\0' a | timeout 1 bash -c "exec 3<>/dev/tcp/127.0.0.1/$P; cat >&3" 2>/dev/null
check "and rubbish" is "$(code $U/)" 200
check "still the same process" is "$(pgrep -f "$T/oxie16web")" "$PID"
echo "$pass passed, $bad failed"
[ $bad = 0 ]
