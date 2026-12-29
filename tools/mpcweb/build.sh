#!/bin/sh
# Builds build/web/mpcweb. From WSL in the repo root:
#   sh tools/mpcweb/build.sh          for this computer (tests)
#   sh tools/mpcweb/build.sh arm64    for the MPC, with docker: build/web/mpcweb.arm64
# Static: it depends on nothing the MPC OS brings or changes.
set -e
cd "$(dirname "$0")/../.."
mkdir -p build/web
FLAGS="-static -O2 -Wall -Wextra -Wno-format-truncation -o"
if [ "$1" = arm64 ]; then
    docker run --rm --platform linux/arm64 -v "$PWD":/w -w /w gcc:14-bookworm sh -c "
        gcc $FLAGS build/web/mpcweb.arm64 tools/mpcweb/mpcweb.c && strip build/web/mpcweb.arm64"
    ls -l build/web/mpcweb.arm64
else
    gcc $FLAGS build/web/mpcweb tools/mpcweb/mpcweb.c
fi
