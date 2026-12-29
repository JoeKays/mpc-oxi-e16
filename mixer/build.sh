#!/bin/sh
# Builds live-web-mixer.so (starter.c). From anywhere, on Linux:
#   sh build.sh          for this computer, in build/
#   sh build.sh arm64    for the MPC, with docker, in build/arm64/
set -e
cd "$(dirname "$0")"
make_in() { echo "gcc -shared -fPIC -fvisibility=hidden -O2 -Wall -Wextra -Wno-format-truncation $2 -o $1/live-web-mixer.so starter.c -ldl"; }
if [ "$1" = arm64 ]; then
    mkdir -p build/arm64
    docker run --rm --platform linux/arm64 -v "$PWD":/w -w /w gcc:12-bullseye sh -c "$(make_in build/arm64) && strip build/arm64/live-web-mixer.so"
    ls -l build/arm64
else
    mkdir -p build
    sh -c "$(make_in build)"
fi
