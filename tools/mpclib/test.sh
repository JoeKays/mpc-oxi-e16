#!/bin/sh
# Builds and runs the host test of mpclib (Linux, g++, lua5.4). From anywhere: sh tools/mpclib/test.sh
set -e
cd "$(dirname "$0")"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
g++ -std=c++17 -O1 -Wall -Wextra tests/test_mpclib.cpp -o "$T/t" -ldl -lpthread
timeout 100 "$T/t"
g++ -std=c++17 -O1 -Wall -Wextra -Wno-format-truncation -fPIC -shared -fvisibility=hidden -Wl,--version-script=exports.map src/mpclib.cpp -o "$T/mpclib.so" -ldl -lpthread
lua5.4 tests/test_files.lua "$T/mpclib.so" "$T"
