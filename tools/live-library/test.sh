#!/bin/sh
# Builds and runs the host test of livelib (Linux, g++, lua5.4). From anywhere: sh tools/live-library/test.sh
set -e
cd "$(dirname "$0")"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
g++ -std=c++17 -O1 -Wall -Wextra tests/test_live_library.cpp -o "$T/t" -ldl -lpthread
timeout 100 "$T/t"
g++ -std=c++17 -O1 -Wall -Wextra -Wno-format-truncation -fPIC -shared -fvisibility=hidden -Wl,--version-script=exports.map src/live-library.cpp -o "$T/live-library.so" -ldl -lpthread
lua5.4 tests/test_files.lua "$T/live-library.so" "$T"
