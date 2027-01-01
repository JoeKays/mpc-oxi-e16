#!/usr/bin/env bash
# tests/test_parts.sh -- do library, web server and layout editor, in the versions of scripts/get-parts.py, work together and with this script?
# The long tests of each part are in its own repository.
#   python3 scripts/get-parts.py; bash tests/test_parts.sh      (needs gcc, g++, lua5.4, curl)
set -u
cd "$(dirname "$0")/.."
T=$(mktemp -d); pass=0; bad=0; P=8616; H=http://127.0.0.1:$P; U=$H/e16layout; L=build/parts/live-library/source; S=build/parts/live-web-server/source; E=build/parts/e16layout/package
if curl -s -o /dev/null --max-time 1 $H/; then echo "port $P is in use here, cannot test"; exit 1; fi
trap 'pkill -f "$T/live-web-server" 2>/dev/null; rm -rf "$T"' EXIT
check() { local what="$1"; shift; if "$@"; then pass=$((pass+1)); echo "PASS  $what"; else bad=$((bad+1)); echo "FAIL  $what"; fi; }
is() { [ "$1" = "$2" ] || { echo "      got [$1], expected [$2]"; return 1; }; }
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$@"; }
until_() { for _ in $(seq 60); do "$@" > /dev/null 2>&1 && return 0; sleep 0.05; done; return 1; }

gcc -static -O1 -w -o "$T/live-web-server" $S/live-web-server.c && g++ -std=c++17 -O1 -fPIC -shared -fvisibility=hidden -w -Wl,--version-script=$L/exports.map $L/src/live-library.cpp -o "$T/live-library.so" -ldl -lpthread || exit 1
M="$T/MPC Documents"; mkdir -p "$M" "$T/addins/old"; cp -r $E "$T/addins/e16layout"
sed -i "s#/nvme/MPC Documents/Devices/OXIE16#$M#" "$T/addins/e16layout/web.conf"; echo "moved = e16layout" > "$T/addins/old/web.conf"
printf '#!/bin/sh\nexec "%s/live-web-server" -d "%s/d" -a "%s/addins"\n' "$T" "$T" "$T" > "$T/start"; chmod +x "$T/start"
# the two closures as they are in OXIE16.lua
cat > "$T/b.lua" <<'EOF'
local T, what = arg[1], arg[2]
local f = assert(io.open("src/OXIE16.lua", "rb")); local all = f:read("a"):gsub("\r", ""); f:close()
local function closure(name) return load((all:match("%-%- BEGIN " .. name:gsub("%p", "%%%0") .. "[^\n]*\n[%w.]+ = (.-)%-%- END "):gsub("^", "return ")))() end
local lib = closure("mpc-live-library/live-library.lua"); lib.PATHS = { T .. "/live-library.so" }; assert(lib.open())
local web = closure("mpc-live-web-server/live-web-server.lua")(lib, "e16layout"); web.PROGRAMS, web.DIR = { T .. "/none", T .. "/start" }, T .. "/d/e16layout"
if what == "start" then io.write(select(2, web.start()))
elseif what == "send" then assert(web.send(arg[3])); io.write(web.watched() and 1 or 0)
elseif what == "take" then for _, l in ipairs(web.take()) do io.write(l[1], l[2], l[3] and " " .. l[3] or "", ";") end
elseif what == "read" then io.write((lib.read(arg[3]))) end
EOF
b() { lua5.4 "$T/b.lua" "$T" "$@" 2> /dev/null; }

check "the script starts the server" is "$(b start)" "server started, port 8616"
until_ curl -sf $H/api/info
check "it knows the editor" is "$(curl -s $H/api/info)" '{"app":"live-web-server","api":1,"apps":[{"id":"e16layout","name":"Live Web E16"}]}'
for f in $E/*.html $E/*.js $E/*.css; do check "its page has ${f##*/}" cmp -s "$f" <(curl -s "$U/${f##*/}"); done
check "the address up to v1.9.3 leads there" is "$(curl -s -o /dev/null -w '%{redirect_url}' $H/old/)" "$U/"
one='{"format":"oxie16-mapping","n":1}'; lay='{"format":"oxie16-qlayout","version":1,"pages":[]}'
check "Save to MPC" is "$(code -X PUT --data-binary "$one" -H 'If-None-Match: *' $U/api/file/mapping)" 200
check "the script reads it" is "$(b read "$M/mapping.json")" "$one"
check "Q-Link layouts" is "$(code -X PUT --data-binary "$lay" -H 'If-None-Match: *' $U/api/file/qlinks)$(cat "$M/qlinks.json")" "200$lay"
curl -sN --max-time 5 $U/api/events > "$T/ev" & CP=$!
until_ test -e "$T/d/e16layout/watch"
check "Live: the script knows that somebody looks" is "$(b send '{"n":1}')" 1
check "the picture arrives" until_ grep -q '^data: {"n":1}' "$T/ev"
kill $CP; wait $CP 2>/dev/null
code --data-binary $'+t3 -2\n!p 7\n' $U/api/do > /dev/null
check "a turn and a press arrive" is "$(b take)" "+t3 -2;!p 7;"
echo "$pass passed, $bad failed"
[ $bad = 0 ]
