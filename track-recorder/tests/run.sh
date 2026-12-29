#!/bin/sh
# Builds and runs all host tests (Linux, g++). MPC_PLUGIN_SDK = a checkout of mpc-plugin-builder-sdk, default: next to the repository.
set -e
cd "$(dirname "$0")"
S=${MPC_PLUGIN_SDK:-}
for d in ../../mpc-plugin-builder-sdk ../../../mpc-plugin-builder-sdk; do [ -n "$S" ] || [ ! -d "$d" ] || S=$d; done
[ -d "$S/framework" ] || { echo "error: mpc-plugin-builder-sdk not found, set MPC_PLUGIN_SDK" >&2; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir "$T/files"
for t in trackmap switches solo stem; do
    echo "== $t"
    g++ -std=c++17 -O1 -I"$S/framework" -I"$S/framework/vst2" -I../src "test_$t.cpp" -o "$T/$t" -ldl -lpthread
    OXIE16_STEM_DIR="$T/files" timeout 120 "$T/$t"
done
