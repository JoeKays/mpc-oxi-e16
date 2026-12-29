#!/bin/sh
# Builds and runs the host test of mpclib (Linux, g++). From anywhere: sh tools/mpclib/test.sh
set -e
cd "$(dirname "$0")"
out=$(mktemp)
trap 'rm -f "$out"' EXIT
g++ -std=c++17 -O1 -Wall -Wextra tests/test_mpclib.cpp -o "$out" -ldl -lpthread
timeout 100 "$out"
