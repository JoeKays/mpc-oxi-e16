#!/bin/sh
# Builds build/web/oxie16web, the editor's web server. From WSL in the repo root:
#   sh tools/web/build.sh          for this computer (tests)
#   sh tools/web/build.sh arm64    for the MPC, with docker; also tools/oxie16bridge.so
# Static: it depends on nothing the MPC OS brings or changes.
set -e
cd "$(dirname "$0")/../.."
mkdir -p build/web
python3 tools/web/embed.py web build/web/assets.h
FLAGS="-static -O2 -Wall -Wextra -Ibuild/web -o"
if [ "$1" = arm64 ]; then
    docker run --rm --platform linux/arm64 -v "$PWD":/w -w /w gcc:14-bookworm sh -c "
        gcc $FLAGS build/web/oxie16web.arm64 tools/web/oxie16web.c && strip build/web/oxie16web.arm64 &&
        gcc -shared -fPIC -O2 -Wall -Wextra -fno-stack-protector -o tools/oxie16bridge.so tools/oxie16bridge.c"
    ls -l build/web/oxie16web.arm64 tools/oxie16bridge.so
else
    gcc $FLAGS build/web/oxie16web tools/web/oxie16web.c
fi
