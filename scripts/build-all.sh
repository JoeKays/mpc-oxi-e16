#!/usr/bin/env bash
# scripts/build-all.sh -- all tests, the arm64 part and build/INSTALL, as much of it as possible at the same time.
#   bash scripts/build-all.sh          everything
#   bash scripts/build-all.sh test     only the tests
#   FRESH=1 bash scripts/build-all.sh  the arm64 part also when its source did not change
# Linux or WSL, with docker, g++, lua5.4, python3, and node if it is there. The tests run in a copy in $TMPDIR: reading over /mnt/c is slow.
set -u
cd "$(dirname "$0")/.."
REPO=$PWD; WHAT=${1:-all}; T=$(mktemp -d); C=$T/e16-main; mkdir -p "$T/log" "$C"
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

# ---- the parts that are projects of their own, in fixed versions; then our add-in for the MPC, only if it changed
python3 scripts/get-parts.py || exit 1
arm() {   # folder
    local out=$1/build/arm64 sum
    sum=$(sha256sum "$1"/*.c "$1/build.sh" | sha256sum)
    if [ -z "${FRESH:-}" ] && [ -f "$out/.built" ] && [ "$(head -n 1 "$out/.built")" = "$sum" ] && tail -n +2 "$out/.built" | sha256sum -c --quiet; then echo "same as before"; return 0; fi
    rm -f "$out/.built"
    docker run --privileged --rm tonistiigi/binfmt --install arm64 > /dev/null 2>&1
    sh "$1/build.sh" arm64 || return 1
    { echo "$sum"; find "$out" -type f -not -name .built -print0 | xargs -0 sha256sum; } > "$T/built" && cp "$T/built" "$out/.built"
}
[ "$WHAT" != all ] || job arm-addin arm addin

# ---- the tests
git ls-files -co --exclude-standard -z | tar --null -T - --ignore-failed-read -cf - 2> /dev/null | tar -xf - -C "$C"
mkdir -p "$C/build"; cp -r build/parts "$C/build/"
lint() {   # luacheck, in an image of its own that is made once
    docker image inspect oxie16-luacheck > /dev/null 2>&1 || printf 'FROM debian:bookworm\nRUN apt-get update && apt-get install -y lua-check\n' | docker build -q -t oxie16-luacheck - || return 1
    docker run --rm -v "$C":/w:ro -w /w oxie16-luacheck luacheck src/OXIE16.lua script/e16mixer.lua
}
here() { ( cd "$C" && "$@" ); }
node_tests() { here node tests/test_web_core.js --lua lua5.4 && here node tests/test_qlinks.js --lua lua5.4; }
job lint lint
job parts here bash tests/test_parts.sh
job starter here bash addin/test_starter.sh
if command -v node > /dev/null; then job node node_tests; else echo "no node here: tests/test_web_core.js and tests/test_qlinks.js are left out"; fi
job launcher here bash tests/test_launcher.sh
for t in mpc e16 mapped ask mapping; do job "lua-$t" here lua5.4 "tests/test_$t.lua"; done
job static here python3 tests/static_check.py src/OXIE16.lua script/e16mixer.lua
job balance here bash scripts/check-balance.sh src/OXIE16.lua script/e16mixer.lua
job embedded here python3 tools/embed-libs.py --check
report; BAD=$?
[ "$WHAT" = all ] || { echo "$(($(date +%s) - BEGIN)) s"; exit $BAD; }
[ $BAD = 0 ] || { echo "not packed"; exit 1; }

# ---- build/INSTALL
D=build/INSTALL; P=$D/OXIE16Setup/pkg; mkdir -p "$P"
pack() {
    set -e
    sh tools/minify-lua.sh src/OXIE16.lua > $P/OXIE16.lua; cp src/OXIE16.ini.in $P/OXIE16.ini
    python3 tools/sign_script.py ./MPC-from-image $P/OXIE16.lua $P/OXIE16.ini > /dev/null
    bash tools/check-ini.sh $P/OXIE16.ini artifact
    rm -rf $P/webmixer $P/WebMixer.lua $P/WebMixer.ini        # up to v2.1.1
    cp script/e16mixer.lua $D/
    bash scripts/pack-parts.sh $P; bash scripts/pack-e16.sh $P
    tr -d '\r' < scripts/stamp-build.sh > "$T/stamp.sh"; bash "$T/stamp.sh" $P
    tr -d '\r' < scripts/launcher/launch.sh > $D/OXIE16Setup/launch.sh; sh -n $D/OXIE16Setup/launch.sh
    cp scripts/launcher/README.md $D/OXIE16Setup/README.md
    bash scripts/pack-uninstaller.sh $D
}
job pack pack; report || exit 1
head -n 1 $P/e16layout/build.txt
cp $P/OXIE16.lua "$C/src/OXIE16.lua"        # the packed one, made smaller, has to work as well
job packed-mapped here lua5.4 tests/test_mapped.lua
job packed-setup bash tests/test_setup.sh $D
report; BAD=$?
echo "$(($(date +%s) - BEGIN)) s"; exit $BAD
