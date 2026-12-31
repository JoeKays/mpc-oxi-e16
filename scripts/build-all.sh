#!/usr/bin/env bash
# scripts/build-all.sh -- all tests, the arm64 parts and build/INSTALL, as much of it as possible at the same time.
#   bash scripts/build-all.sh          everything
#   bash scripts/build-all.sh test     only the tests
#   FRESH=1 bash scripts/build-all.sh  arm64 parts also when their sources did not change
# Linux or WSL, with docker, g++, lua5.4, python3. The tests run in a copy in $TMPDIR: reading over /mnt/c is slow.
# Not in here, run on Windows when their sources change: scripts/build-track-recorder.py, tools/live-library/build.py, tests with node.
set -u
cd "$(dirname "$0")/.."
REPO=$PWD; WHAT=${1:-all}; T=$(mktemp -d); C=$T/e16-main; mkdir -p "$T/log" "$C"
SDK=${MPC_PLUGIN_SDK:-$REPO/../mpc-plugin-builder-sdk}; SDK=$(cd "$SDK" && pwd)
trap 'rm -rf "$T"' EXIT
BEGIN=$(date +%s); JOBS=()

job() {   # name command...: in the background, output in a file
    local n=$1; shift; JOBS+=("$n")
    ( s=$(date +%s); "$@" > "$T/log/$n" 2>&1; echo "$? $(($(date +%s) - s))" > "$T/log/$n.end" ) &
}
report() {   # waits for all, says how it went, false if anything failed
    wait; local n r s bad=0
    for n in "${JOBS[@]}"; do
        read -r r s < "$T/log/$n.end"
        if [ "$r" = 0 ]; then printf 'ok    %3d s  %-16s %s\n' "$s" "$n" "$(grep -aE 'passed|PASSED|same as before|warnings' "$T/log/$n" | tail -n 1 | sed 's/\x1b\[[0-9;]*m//g')"
        else bad=1; printf 'FAIL  %3d s  %s\n' "$s" "$n"; tail -n 25 "$T/log/$n" | sed 's/^/      | /'; fi
    done
    JOBS=(); return $bad
}

# ---- the parts for the MPC: only what changed
arm() {   # name output-folder command...; the sources are the folder of the same name and what all share
    local n=$1 out=$2 sum; shift 2
    sum=$( { find "$n" tools/live-web-server -type f \( -name '*.c' -o -name '*.h' -o -name '*.lua' -o -name '*.sh' -o -name 'Makefile' \) -not -path '*/build*/*' -print0 | sort -z | xargs -0 sha256sum; echo "$*"; } | sha256sum)
    if [ -z "${FRESH:-}" ] && [ -f "$out/.built" ] && [ "$(head -n 1 "$out/.built")" = "$sum" ] && tail -n +2 "$out/.built" | sha256sum -c --quiet; then echo "same as before"; return 0; fi
    rm -f "$out/.built"
    "$@" || return 1
    { echo "$sum"; find "$out" -type f -not -name .built -print0 | xargs -0 sha256sum; } > "$T/built-${n//\//-}" && cp "$T/built-${n//\//-}" "$out/.built"
}
if [ "$WHAT" = all ]; then
    docker run --privileged --rm tonistiigi/binfmt --install arm64 > /dev/null 2>&1
    job arm-output-recorder arm output-recorder output-recorder/build-aarch64 make -C output-recorder aarch64
    job arm-server arm tools/live-web-server tools/live-web-server/build/arm64 sh tools/live-web-server/build.sh arm64
    for n in mixer editor addin; do job arm-$n arm $n $n/build/arm64 sh $n/build.sh arm64; done
fi

# ---- the tests
git ls-files -co --exclude-standard -z | tar --null -T - --ignore-failed-read -cf - 2> /dev/null | tar -xf - -C "$C"
lint() {   # luacheck, in an image of its own that is made once
    docker image inspect oxie16-luacheck > /dev/null 2>&1 || printf 'FROM debian:bookworm\nRUN apt-get update && apt-get install -y lua-check\n' | docker build -q -t oxie16-luacheck - || return 1
    docker run --rm -v "$C":/w:ro -w /w oxie16-luacheck luacheck src/OXIE16.lua mixer/WebMixer.lua script/e16mixer.lua
}
plugin() { ( cd "$C/track-recorder/tests" && g++ -std=c++17 -O1 -I"$SDK/framework" -I"$SDK/framework/vst2" -I../src "$1.cpp" -o "$T/$1" -ldl -lpthread && timeout 100 "$T/$1" ); }
here() { ( cd "$C" && "$@" ); }
web() { here bash tests/test_web_server.sh && here bash tools/live-web-server/test_starter.sh && here bash mixer/test_starter.sh && here bash editor/test_starter.sh && here bash addin/test_starter.sh; }   # one port: one after the other
job lint lint
job web web
job launcher here bash tests/test_launcher.sh
job library here sh tools/live-library/test.sh
for t in trackmap stem switches solo; do job "plugin-$t" plugin "test_$t"; done
for t in mpc e16 mapped mixer ask mapping; do job "lua-$t" here lua5.4 "tests/test_$t.lua"; done
job static here python3 tests/static_check.py src/OXIE16.lua mixer/WebMixer.lua script/e16mixer.lua
job balance here bash scripts/check-balance.sh src/OXIE16.lua mixer/WebMixer.lua script/e16mixer.lua
job embedded here python3 tools/embed-libs.py --check
report; BAD=$?
[ "$WHAT" = all ] || { echo "$(($(date +%s) - BEGIN)) s"; exit $BAD; }
[ $BAD = 0 ] || { echo "not packed"; exit 1; }

# ---- build/INSTALL
D=build/INSTALL; P=$D/OXIE16Setup/pkg; N="JoeKays - VST - Track Rec"; mkdir -p "$P"
pack() {
    set -e
    sh tools/minify-lua.sh src/OXIE16.lua > $P/OXIE16.lua; cp src/OXIE16.ini.in $P/OXIE16.ini
    python3 tools/sign_script.py ./MPC-from-image $P/OXIE16.lua $P/OXIE16.ini > /dev/null
    bash tools/check-ini.sh $P/OXIE16.ini artifact
    MPC_BIN=$REPO/MPC-from-image bash scripts/pack-mixer.sh $P
    cp script/e16mixer.lua $D/
    rm -rf $P/output-recorder $P/track-recorder; mkdir -p $P/output-recorder $P/track-recorder
    for f in build-aarch64/live-output-recorder.so addin.manifest mpc-plugin.json install.sh uninstall.sh addin-lib.sh; do cp output-recorder/$f $P/output-recorder/; done
    sed -i 's/\r$//' $P/output-recorder/*.sh $P/output-recorder/*.json $P/output-recorder/*.manifest
    cp -r "track-recorder/build/$N" $P/track-recorder/
    bash scripts/pack-addin.sh $P; bash scripts/pack-editor.sh $P; bash scripts/pack-e16.sh $P
    tr -d '\r' < scripts/stamp-build.sh > "$T/stamp.sh"; bash "$T/stamp.sh" $P
    tr -d '\r' < scripts/launcher/launch.sh > $D/OXIE16Setup/launch.sh; sh -n $D/OXIE16Setup/launch.sh
    cp scripts/launcher/README.md $D/OXIE16Setup/README.md
    bash scripts/pack-uninstaller.sh $D
}
job pack pack; report || exit 1
head -n 1 $P/e16layout/build.txt
cp $P/OXIE16.lua "$C/src/OXIE16.lua"; cp $P/WebMixer.lua "$C/mixer/WebMixer.lua"        # the packed ones, made smaller, have to work as well
job packed-mapped here lua5.4 tests/test_mapped.lua
job packed-mixer here lua5.4 tests/test_mixer.lua
report; BAD=$?
echo "$(($(date +%s) - BEGIN)) s"; exit $BAD
