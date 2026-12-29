#!/bin/sh
# Builds the server. From anywhere, on Linux:
#   sh build.sh          build/live-web-server and build/live-web-server.so for this computer (tests)
#   sh build.sh arm64    the same for the MPC, with docker, in build/arm64/
# The program is static: it depends on nothing the MPC OS brings or changes. The library only starts it (starter.c).
set -e
cd "$(dirname "$0")"
FLAGS="-O2 -Wall -Wextra -Wno-format-truncation"
make_in() {
    echo "gcc -static $FLAGS -o $1/live-web-server live-web-server.c && gcc -shared -fPIC -fvisibility=hidden $FLAGS -o $1/live-web-server.so starter.c -ldl"
}
if [ "$1" = arm64 ]; then
    mkdir -p build/arm64
    docker run --rm --platform linux/arm64 -v "$PWD":/w -w /w gcc:12-bullseye sh -c "$(make_in build/arm64) && strip build/arm64/*"
    ls -l build/arm64
else
    mkdir -p build
    sh -c "$(make_in build)"
fi
