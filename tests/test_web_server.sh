#!/usr/bin/env bash
# tests/test_web_server.sh -- live-web-server with the page of OXIE16, started by a real Lua through the library, as on the MPC.
#   bash tests/test_web_server.sh      (needs gcc, g++, lua5.4, curl)
set -u
cd "$(dirname "$0")/.."
T=$(mktemp -d); pass=0; bad=0; P=8616; H=http://127.0.0.1:$P; U=$H/e16layout
if curl -s -o /dev/null --max-time 1 $H/; then echo "port $P is in use here, cannot test"; exit 1; fi
finish() { pkill -f "$T/live-web-server" 2>/dev/null; rm -rf "$T"; }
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
sh tools/live-web-server/build.sh && cp tools/live-web-server/build/live-web-server "$T/" && echo bind=0.0.0.0 > "$T/live-web-server.conf" && g++ -std=c++17 -O1 -fPIC -shared -fvisibility=hidden -w -Wl,--version-script=tools/live-library/exports.map tools/live-library/src/live-library.cpp -o "$T/live-library.so" -ldl -lpthread || exit 1
M="$T/MPC Documents"; A="$T/addins"; mkdir -p "$M" "$A/e16layout" "$A/sidekick"
cp editor/web/* tools/live-web-server/page/* "$A/e16layout/"; sed "s#/nvme/MPC Documents/Devices/OXIE16#$M#" editor/web/web.conf > "$A/e16layout/web.conf"
# the server with the folders of this test, as the script starts it
printf '#!/bin/sh\nexec "%s/live-web-server" -d "%s/d" -a "%s"\n' "$T" "$T" "$A" > "$T/start"; chmod +x "$T/start"
cat > "$T/b.lua" <<'EOF'
local T = arg[1]
local lib = dofile("tools/live-library/live-library.lua"); lib.PATHS = { T .. "/live-library.so" }; assert(lib.open())
local web = dofile("tools/live-web-server/live-web-server.lua")(lib, "e16layout"); web.PROGRAMS, web.DIR = { T .. "/none", T .. "/" .. (arg[3] or "start") }, T .. "/d/e16layout"
if arg[2] == "start" then
  local keep = io.open(T .. "/live-library.so")                 -- an open file the server must not inherit
  io.write(select(2, web.start()))
elseif arg[2] == "take" then
  local o = {}
  for _, l in ipairs(web.take()) do o[#o + 1] = l[1] .. l[2] .. (l[3] and " " .. l[3] or "") end
  io.write(#o > 0 and table.concat(o, "|") or "none")
else
  local text = arg[2]
  if arg[3] then text = text:rep(tonumber(arg[3])) end
  if text ~= "" then assert(web.send(text)) end
  io.write(web.watched() and 1 or 0)
end
EOF
b() { lua5.4 "$T/b.lua" "$T" "$@"; }

check "without a server nothing breaks" is "$(b start nothere)" "no server installed, everything else works without it"
check "the picture is written without a server too" is "$(b '{"n":0}')" 0
check "started" is "$(LD_PRELOAD= b start 2>/dev/null)" "server started, port 8616"
sleep 0.3
check "a second one notices the first" is "$(b start 2>/dev/null)" "server is running already, port 8616"
check "exactly one runs" is "$(pgrep -fc "^$T/live-web-server")" 1
PID=$(pgrep -f "^$T/live-web-server")
check "it holds no foreign files" is "$(ls -l /proc/$PID/fd | grep -c live-library.so)" 0
check "the editor" is "$(code $U/)" 200
for f in editor/web/*.html editor/web/*.js editor/web/*.css tools/live-web-server/page/*; do check "same $f" cmp -s "$f" <(curl -s "$U/$(basename "$f")"); done
loc() { curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$1"; }
check "the only app opens by itself" is "$(loc $H/)" "302 $U/"
check "also without the last slash" is "$(loc $U)" "302 $U/"
check "its settings are not for the browser" is "$(code $U/web.conf)" 404
check "nor other files of the folder" is "$(code $U/LICENSE-e16-launcher)" 404
check "a folder without web.conf is no app" is "$(code $H/sidekick/)" 404
check "no other files" is "$(code --path-as-is $U/../../etc/passwd)$(code --path-as-is $U/../sidekick/x.js)$(code --path-as-is $H/../e16layout/app.js)" 404404404
check "nor encoded ones" is "$(code $U/..%2f..%2fetc%2fpasswd)" 404
check "nothing can be written" is "$(code -X POST -d x $U/api/live)" 405
check "info" is "$(curl -s $U/api/info)$(curl -s $H/api/info)" '{"app":"e16layout","api":1}{"app":"live-web-server","api":1,"apps":[{"id":"e16layout","name":"Live Web E16"}]}'
printf 'v9, built today\n%s %s\n%s %s\n%s %s\n' "$(sha256sum "$T/live-library.so" | cut -d' ' -f1)" "$T/live-library.so" 0000 "$T/b.lua" 0000 "$T/not there" > "$A/e16layout/build.txt"
L=$(curl -s --max-time 20 $U/api/log)
check "the log: the version" is "$(head -n 1 <<< "$L")" "Live Web E16 v9, built today"
check "a file of this package" grep -q "^ok        $T/live-library.so" <<< "$L"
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
mkdir "$A/webmixer"; cp mixer/web/* tools/live-web-server/page/* "$A/webmixer/"; sed "s#/nvme/MPC Documents/Devices/WebMixer#$M#" mixer/web/web.conf > "$A/webmixer/web.conf"
touch "$M/track-template.xtp" "$M/track-template.xtd" "$M/other.xtd"
"$T/live-web-server" -f -p 8627 -d "$T/s" -a "$A" -s "$T/seq" 2>/dev/null & SP=$!; sleep 0.3
PORTS=$(curl -s http://127.0.0.1:8627/api/ports); TPLS=$(curl -s http://127.0.0.1:8627/webmixer/api/dir/templates); kill $SP; wait $SP 2>/dev/null
check "the track templates" is "$TPLS" '["track-template.xtd","track-template.xtp"]'; rm "$M"/*
for f in mixer/web/*.html mixer/web/*.js mixer/web/*.css; do check "same $f" cmp -s "$f" <(curl -s "$H/webmixer/$(basename "$f")"); done
check "two apps: the first page lists them" is "$(curl -s -L $H/ | grep -o "href='/[a-z0-9]*/'" | sort | tr '\n' ' ')" "href='/e16layout/' href='/webmixer/' "
mkdir "$A/old"; echo "moved = e16layout" > "$A/old/web.conf"
check "an app that moved: old links lead there" is "$(loc $H/old/) $(loc $H/old) $(loc $H/old/log.html)" "302 $U/ 302 $U/ 302 $U/log.html"
check "nothing else" is "$(code -X POST --data-binary '+t1 1' $H/old/api/do)" 404
check "and it is in no list" is "$(curl -s $H/ | grep -c /old/)$(curl -s $H/api/info | grep -c '"old"')" 00
rm -r "$A/webmixer" "$A/old"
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
check "still the same process" is "$(pgrep -f "^$T/live-web-server")" "$PID"

echo "-- mapping.json"
P2=8618; W=http://127.0.0.1:$P2/e16layout/api; V=$W/file/mapping
"$T/live-web-server" -f -p $P2 -d "$T/d2" -a "$A" 2>/dev/null & sleep 0.4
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
printf 'PUT /e16layout/api/file/mapping HTTP/1.1\r\nHost: x\r\nContent-Length: 500\r\n\r\n{"format":"oxie16-mapping"' | timeout 1 bash -c "exec 3<>/dev/tcp/127.0.0.1/$P2; cat >&3"
check "half a one changes nothing" is "$(cat "$M/mapping.json")" "$two"
check "no leftovers" is "$(ls "$M" | tr '\n' ' ')" "mapping.json mapping.json.bak "
chmod 555 "$M"; [ "$(id -u)" = 0 ] || check "a full or locked drive is reported" is "$(put "$one")" 507; chmod 755 "$M"
echo "-- qlinks.json"
MV=$V; V=$W/file/qlinks; lay='{"format":"oxie16-qlayout","version":1,"pages":[]}'
check "none yet" is "$(code $V)" 404
check "a mapping does not belong there" is "$(put "$one" -H 'If-None-Match: *')" 400
check "layouts do" is "$(put "$lay" -H 'If-None-Match: *')" 200
check "in their own file" is "$(cat "$M/qlinks.json")" "$lay"
check "and come back" is "$(curl -s $V)" "$lay"
check "the mapping is untouched" is "$(cat "$M/mapping.json")" "$two"
check "layouts are no mapping" is "$(code -X PUT --data-binary "$lay" $MV)" 400
V=$MV
echo "-- MPC Gateway in front"
G=(-H "Host: 127.0.0.1:$P2" -H 'X-Forwarded-Proto: https' -H 'X-Forwarded-Host: mpc-live-iii.local' -H 'Origin: https://mpc-live-iii.local')
gw() { code -X POST --data-binary '+t1 1' "$@" $W/do; }
check "its page may turn" is "$(gw "${G[@]}")" 200
check "a foreign page behind it may not" is "$(gw "${G[@]:0:6}" -H 'Origin: https://example.com')" 403
check "nor with a name that is not at home" is "$(gw -H 'X-Forwarded-Proto: https' -H 'X-Forwarded-Host: example.com' -H 'Origin: https://example.com')" 403
check "nor without the gateway" is "$(gw -H 'Origin: https://mpc-live-iii.local')" 403
IP=$(hostname -I | tr ' ' '\n' | grep -m1 -E '^[0-9.]+$')
if [ -n "$IP" ]; then check "nobody in the network can say to be the gateway" is "$(code -X POST --data-binary '+t1 1' "${G[@]}" http://$IP:$P2/e16layout/api/do)" 403; fi
check "the ports below the app too" is "$(code $W/ports)" 200
echo "-- bind"
mkdir "$T/bind"; cp "$T/live-web-server" "$T/bind/"
try() { printf '# x\n bind = %s \n' "$1" > "$T/bind/live-web-server.conf"; "$T/bind/live-web-server" -f -p 8629 -d "$T/d3" -a "$A" 2> "$T/bind/log" & BP=$!; sleep 0.4
  R="$(code http://127.0.0.1:8629/api/info) $(code --max-time 1 http://${IP:-127.0.0.2}:8629/api/info)"; kill $BP; wait $BP 2>/dev/null; echo "$R"; }
"$T/bind/live-web-server" -f -p 8629 -d "$T/d3" -a "$A" 2> /dev/null & BP=$!; sleep 0.4
check "without settings only the MPC itself" is "$(code http://127.0.0.1:8629/api/info) $(code --max-time 1 http://${IP:-127.0.0.2}:8629/api/info)" "200 000"; kill $BP; wait $BP 2>/dev/null
check "open for the network" is "$(try 0.0.0.0)" "200 200"
check "only the MPC itself" is "$(try 127.0.0.1)" "200 000"
check "a typing mistake does not open it" is "$(try 127.0.0.l)" "200 000"
check "and is in the log" grep -q 'is no address' "$T/bind/log"
echo "-- the question on the MPC"
Q="$T/bind/live-web-server"; CF="$T/bind/live-web-server.conf"; X=(-p 8629 -d "$T/d3" -a "$A")
ask() { "$Q" "$@" "${X[@]}" 2>/dev/null; echo $?; }
reach() { echo "$(code http://127.0.0.1:8629/api/info) $(code --max-time 1 http://${IP:-127.0.0.2}:8629/api/info)"; }
running() { pgrep -fc "^$Q -"; }
printf '# mine\nbind=127.0.0.1\n# end' > "$CF"; rm -f "$T/d3/asking"
"$Q" -q "${X[@]}"; check "closed and never answered: ask" is $? 10
"$Q" -q "${X[@]}"; check "only one script asks" is $? 0
check "again at the next start of the MPC" is "$(ask -q)" 10
"$Q" "${X[@]}" 2>/dev/null; sleep 0.3; check "closed" is "$(reach)" "200 000"
check "yes" is "$(ask -o)" 0; sleep 0.3
check "open at once" is "$(reach)" "200 200"
check "one server runs" is "$(running)" 1
check "the settings: the rest stays" is "$(cat "$CF")" "# mine
bind=0.0.0.0
# end
asked=1"
[ -z "$IP" ] || check "the address to show" grep -qx "$IP" "$T/d3/address"
check "and the name" is "$(tail -n 1 "$T/d3/address")" "$(hostname)"
check "not this computer's own" is "$(grep -c '^127' "$T/d3/address")" 0
check "nobody asks any more" is "$(ask -q)" 0
printf 'bind=127.0.0.1\n' > "$CF"; check "no" is "$(ask -n)$(cat "$CF" | tr '\n' ' ')" "0bind=127.0.0.1 asked=1 "
check "and nobody asks again" is "$(ask -q)" 0
rm "$CF"; check "yes without settings" is "$(ask -o)$(cat "$CF" | tr '\n' ' ')" "0bind=0.0.0.0 asked=1 "
sleep 0.2; check "still one server" is "$(running)" 1
cp "$Q" "$Q.new"; mv "$Q.new" "$Q"; check "also over an older copy" is "$(ask -o)" 0; sleep 0.2; check "that is gone then" is "$(running)" 1
check "the server of the others still runs" is "$(code $U/)" 200
pkill -f "^$Q -"
echo "-- hands"
t() { lua5.4 "$T/b.lua" "$T" take; }
D=$U/api/do
post() { code -X POST --data-binary "$1" "${@:2}" $D; }
check "nothing done" is "$(t)" none
check "a turn" is "$(post $'+t3 -2\n')" 200
check "arrives" is "$(t)" "+t3 -2"
check "once" is "$(t)" none
post $'+t0 1' >/dev/null; post $'+t0 2\n+f15 5\n!p 7\n' >/dev/null; post $'+t0 200\n!h 0\n!p 7\n' >/dev/null
check "the first" is "$(t)" "+t0 1"; sleep 0.1
check "the others together: turns add up, every press counts" is "$(t)" "+t0 202|+f15 5|!p 7|!h 0|!p 7"
post $'x 1\n+a\n+a b\n+a 1x\n+ 5\n=\n=k\n!\n\n\n+a 999999999\n=averyveryveryverylongkeyname 1\n!bad\tone\n' >/dev/null
check "nonsense does nothing" is "$(t)" none
post $'=m1 0 8\n' >/dev/null; post $'=a 1\n=b 5\n=a 2\n=c x y z\n=b 9\n' >/dev/null
check "first the one that waits" is "$(t)" "=m1 0 8"; sleep 0.1
check "only the newest of each, in its place" is "$(t)" "=a 2|=b 9|=c x y z"
post "$(for i in $(seq 15); do echo "=k$i $i"; done)" >/dev/null
check "twelve at a time" is "$(t | tr '|' '\n' | wc -l)" 11; sleep 0.1
check "then the rest" is "$(t)" "=k13 13|=k14 14|=k15 15"
check "a foreign page may not turn" is "$(post $'+t3 1\n' -H 'Origin: https://example.com')" 403
post $'+t3 9\n' >/dev/null; sleep 1.4
check "what nobody took in time is not done later" is "$(t)" none
echo "-- more than one app"
mkdir "$A/meter"; printf '# mine\nname = Meters <&> "more"\nfile x = relative | y\n' > "$A/meter/web.conf"; echo hello > "$A/meter/index.html"
check "a new one is there at once" is "$(curl -s $H/meter/)" hello
check "the list, for the page" is "$(curl -s $H/ | grep -o '<a .*</a>')" "<a href='/e16layout/'>Live Web E16</a><a href='/meter/'>Meters &#60;&#38;&#62; &#34;more&#34;</a>"
check "and for programs" is "$(curl -s $H/api/info | python3 -c 'import json,sys; print([a["name"] for a in json.load(sys.stdin)["apps"]])')" "['Live Web E16', 'Meters <&> \"more\"']"
check "a file it does not name" is "$(code $H/meter/api/file/x)$(code $H/meter/api/file/mapping)$(code $H/meter/api/dir/templates)" 404404404
code -X POST --data-binary '+a 1' $H/meter/api/do >/dev/null
check "its hands are its own" is "$(t)$(cat "$T/d/meter/do")" "none+a 1"
printf 'file note = %s/note.json | {\n' "$M" >> "$A/meter/web.conf"
check "changed settings count at once" is "$(code -X PUT --data-binary '{"a":1}' $H/meter/api/file/note)$(cat "$M/note.json")" '200{"a":1}'
rm -r "$A/meter"; check "one that is removed is gone" is "$(code $H/meter/) $(loc $H/)" "404 302 $U/"
check "still the same process" is "$(pgrep -f "^$T/live-web-server -d")" "$PID"
echo "$pass passed, $bad failed"
[ $bad = 0 ]
