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

cat > "$T/seq" <<'EOF'
Client info
  cur  clients : 7

Client   0 : "System" [Kernel Legacy]
  Port   0 : "Timer" (Rwe-) [In/Out]
Client  16 : "MPC LIVE III" [Kernel Legacy]
  Port   0 : "Public" (RWeX) [In/Out]
  Port   1 : "Private" (RWeX) [In/Out]
  Port   2 : "DIN-A" (RWeX) [In/Out]
    Connecting To: 128:0
Client  20 : "f_midi" [Kernel Legacy]
  Port   0 : "f_midi-0" (RWeX) [In/Out]
  Port   1 : "f_midi-1" (RWeX) [In/Out]
  Port   2 : "f_midi-2" (RWeX) [In/Out]
Client  24 : "E16 Launcher" [Kernel Legacy]
  Port   0 : "E16 Launcher MIDI 1" (RWeX) [In/Out]
Client  28 : "Keys" [Kernel Legacy]
  Port   0 : "Keys" (R-e-) [In]
Client 128 : "MPC 3" [User Legacy]
  Port   0 : "MPC LIVE III DIN-A" (-we-) [Out]
  Output pool :
    Pool size          : 500
Client 129 : "JUCE" [User Legacy]
  Port   0 : "Virtual MIDI Output 1" (-We-) [Out]
  Port   1 : "Virtual MIDI Output 2" (-We-) [Out]
  Port   2 : "Virtual MIDI Input 1" (R-e-) [In]
  Port   3 : "Virtual MIDI Input 2" (R-e-) [In]
Client 130 : "Boutons Pistes" [User Legacy]
  Port   0 : "Boutons Pistes" (RWe-) [In/Out]
EOF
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
check "info" is "$(curl -s $U/api/info)" '{"app":"oxie16","api":5}'
printf 'v9, built today\n%s %s\n%s %s\n%s %s\n' "$(sha256sum "$T/bridge.so" | cut -d' ' -f1)" "$T/bridge.so" 0000 "$T/b.lua" 0000 "$T/not there" > "$T/build.txt"
L=$(curl -s --max-time 20 $U/api/log)
check "the log: the version" is "$(head -n 1 <<< "$L")" "OXIE16 v9, built today"
check "a file of this package" grep -q "^ok        $T/bridge.so" <<< "$L"
check "one from elsewhere" grep -q "^DIFFERENT $T/b.lua" <<< "$L"
check "one that is not there" grep -q "^MISSING   $T/not there" <<< "$L"
check "and the messages" grep -q '^--- log' <<< "$L"
sleep 0.4; check "not for a foreign page" is "$(curl -s -D - -o /dev/null -H 'Origin: https://example.com' $U/api/log | grep -ci '^access-control')" 0
cat > "$T/h.cpp" <<'EOF'
#include <cstdio>
#include <functional>
#include <string>
int main(int, char **a) { printf("%d", (int)std::hash<std::string>()(a[1])); }
EOF
g++ -o "$T/h" "$T/h.cpp"
mkdir -p "$T/tpl"; touch "$T/tpl/track-template.xtp" "$T/tpl/track-template.xtd" "$T/tpl/track-template.xtk"
"$T/oxie16web" -f -p 8627 -d "$T/s" -m "$T/tpl" -s "$T/seq" 2>/dev/null & SP=$!; sleep 0.3
PORTS=$(curl -s http://127.0.0.1:8627/api/ports); TPLS=$(curl -s http://127.0.0.1:8627/api/templates); kill $SP; wait $SP 2>/dev/null
check "the track templates" is "$TPLS" '["Drum","Plugin"]'
w() { printf '"%s":"%s"' "$("$T/h" "$1$2")" "${3:-$1}"; }
D1="MPC LIVE III DIN-A"; E1="E16 Launcher MIDI 1"; B1="Boutons Pistes"; U1="USB MIDI Port 1"; U2="USB MIDI Port 2"; J="JUCE Virtual MIDI"
check "the MIDI ports, by the MPC's names and numbers" is "$PORTS" "{\"in\":{$(w "$D1" Input "MPC 1"),$(w "$U1" Input),$(w "$U2" Input),$(w "$E1" Input),$(w Keys Input),$(w "$J Input 2" Input Remote),$(w "$B1" Input)},\"out\":{$(w "$D1" Output "MPC A"),$(w "$U1" Output),$(w "$U2" Output),$(w "$E1" Output),$(w "$J Output 2" Output Remote),$(w "$B1" Output)}}"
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

echo "-- mapping.json"
M="$T/MPC Documents"; mkdir "$M"; P2=8618; V=http://127.0.0.1:$P2/api/mapping
"$T/oxie16web" -f -p $P2 -d "$T/d2" -m "$M" 2>/dev/null & sleep 0.4
one='{"format":"oxie16-mapping","n":1}'; two='{"format":"oxie16-mapping","n":2}'
tag() { curl -s -D - -o /dev/null $V | tr -d '\r' | sed -n 's/^ETag: //p'; }
put() { code -X PUT --data-binary "$1" -H 'Content-Type: application/json' "${@:2}" $V; }
check "none yet" is "$(code $V)" 404
check "the first one" is "$(put "$one" -H 'If-None-Match: *')" 200
check "is in the file" is "$(cat "$M/mapping.json")" "$one"
check "and comes back" is "$(curl -s $V)" "$one"
check "its tag is the signature of OXIE16.lua" is "$(tag)" "\"$(python3 -c 'import sys
s=sys.argv[1].encode();h=2166136261
for c in s: h=((h^c)*16777619)&0xffffffff
print("%d:%d"%(len(s),h))' "$one")\""
check "not over an unknown one" is "$(put "$two" -H 'If-None-Match: *')" 412
check "nor over a changed one" is "$(put "$two" -H 'If-Match: "1:2"')" 412
check "over the known one" is "$(put "$two" -H "If-Match: $(tag)")" 200
check "the one before is kept" is "$(cat "$M/mapping.json.bak")" "$one"
check "no rubbish" is "$(put 'hello')" 400
check "no other JSON" is "$(put '{"a":1}')" 400
head -c 70000 /dev/zero | tr '\0' ' ' > "$T/big"
check "not too big" is "$(code -X PUT --data-binary @"$T/big" $V)" 413
{ printf '{"format":"oxie16-mapping","x":"'; head -c 60000 /dev/zero | tr '\0' y; printf '"}'; } > "$T/full"
check "a full one" is "$(code -X PUT --data-binary @"$T/full" $V)" 200
check "whole" cmp -s "$T/full" "$M/mapping.json"
check "a page on this computer may ask" is "$(code -X OPTIONS -H 'Origin: http://localhost:8616' $V)" 200
check "and save" is "$(put "$one" -H 'Origin: http://localhost:8616')" 200
check "the server's own page too" is "$(put "$two" -H "Origin: http://127.0.0.1:$P2")" 200
check "a foreign page may not" is "$(put "$one" -H 'Origin: https://example.com')" 403
check "nor one without a name" is "$(put "$one" -H 'Origin: null')" 403
check "nothing changed" is "$(cat "$M/mapping.json")" "$two"
printf 'PUT /api/mapping HTTP/1.1\r\nHost: x\r\nContent-Length: 500\r\n\r\n{"format":"oxie16-mapping"' | timeout 1 bash -c "exec 3<>/dev/tcp/127.0.0.1/$P2; cat >&3"
check "half a one changes nothing" is "$(cat "$M/mapping.json")" "$two"
check "no leftovers" is "$(ls "$M" | tr '\n' ' ')" "mapping.json mapping.json.bak "
chmod 555 "$M"; [ "$(id -u)" = 0 ] || check "a full or locked drive is reported" is "$(put "$one")" 507; chmod 755 "$M"
echo "-- qlinks.json"
MV=$V; V=http://127.0.0.1:$P2/api/qlinks; lay='{"format":"oxie16-qlayout","version":1,"pages":[]}'
check "none yet" is "$(code $V)" 404
check "a mapping does not belong there" is "$(put "$one" -H 'If-None-Match: *')" 400
check "layouts do" is "$(put "$lay" -H 'If-None-Match: *')" 200
check "in their own file" is "$(cat "$M/qlinks.json")" "$lay"
check "and come back" is "$(curl -s $V)" "$lay"
check "the mapping is untouched" is "$(cat "$M/mapping.json")" "$two"
check "layouts are no mapping" is "$(code -X PUT --data-binary "$lay" $MV)" 400
V=$MV
echo "-- hands"
cat > "$T/t.lua" <<'EOF'
local f = assert(package.loadlib(arg[1] .. "/bridge.so", "oxie16_take"))
local r = { f(arg[1] .. "/d2", 987654321, 0, 0, 0, 0, 0, 0, 0, 0) }
if r[2] ~= 1 then print("none") return end
local b, o = { string.unpack(("i1"):rep(64), string.pack("<" .. ("i8"):rep(8), table.unpack(r, 3, 10))) }, {}
for i = 1, 64 do local x = b[i] if x ~= 0 then o[#o + 1] = i - 1 .. "=" .. x end end
print(table.concat(o, " "))
EOF
t() { lua5.4 "$T/t.lua" "$T"; }
D=http://127.0.0.1:$P2/api/do
post() { code -X POST --data-binary "$1" "${@:2}" $D; }
check "nothing done" is "$(t)" none
check "a turn" is "$(post $'t 3 -2 0\n')" 200
check "arrives" is "$(t)" "3=-2"
check "once" is "$(t)" none
post $'t 0 1 0\n' >/dev/null; post $'t 0 2 0\nt 15 5 1\np 7\n' >/dev/null; post $'t 0 200 0\nh 0\ng 16\n' >/dev/null
check "the first" is "$(t)" "0=1"; sleep 0.1
check "the others together, big ones in pieces" is "$(t)" "0=127 31=5 32=112 33=7 34=104 36=103 37=16"; sleep 0.1
check "the rest" is "$(t)" "0=75"
post $'t 16 1 0\nt -1 1 0\nx 1\np 99\ng 0\nt 1\n\n\nt a b c' >/dev/null
check "nonsense does nothing" is "$(t)" none
post $'m 2 5 9000\n' >/dev/null
check "the mixer: a volume" is "$(t)" "48=2 49=5 50=40 51=35"; sleep 0.1
post $'m 1 0 8\n' >/dev/null; post $'m 2 155 1\nm 2 155 2\nm 8 3 1\nm 1 4 9\nm 9 3 1\nm 10 3 1\nm 11 3 0\n' >/dev/null
check "first the one that waits" is "$(t)" "48=1 50=8"; sleep 0.1
check "four at a time, only the newest of each" is "$(t)" "48=2 49=-101 50=2 52=8 53=3 54=1 56=1 57=4 58=9 60=9 61=3 62=1"; sleep 0.1
check "then the others" is "$(t)" "48=10 49=3 50=1 52=11 53=3"
post $'m 0 1 1\nm 37 1 1\nm 2 156 1\nm 2 1 16384\nm 2 1 -1\nm 2 1\n' >/dev/null
check "no nonsense" is "$(t)" none
check "a foreign page may not turn" is "$(post $'t 3 1 0\n' -H 'Origin: https://example.com')" 403
post $'t 3 9 0\n' >/dev/null; sleep 1.4
check "what nobody took in time is not done later" is "$(t)" none
echo "$pass passed, $bad failed"
[ $bad = 0 ]
