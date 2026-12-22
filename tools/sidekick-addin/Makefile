# sidekick-addin build (run in WSL)
#
# host-test: x86_64 self-test, needs nothing but gcc (no Lua, no cross
#            toolchain, no docker). Gate for any device install.
# aarch64:   the .so for MPC Gen2, built like tools/oxie16bridge.c: in the
#            gcc:14-bookworm arm64 docker image, with -fno-stack-protector
#            (the MPC processes must not need __stack_chk_* symbols).
#            If this dies with "exec format error": the WSL kernel has no
#            arm64 emulation registered. Fix once per docker update:
#              docker run --privileged --rm tonistiigi/binfmt --install arm64
# aarch64-cc: alternative if you have the plain cross toolchain installed
#            (sudo apt install gcc-aarch64-linux-gnu).
#
# install:   after `make aarch64`, copy this folder to the device (scp or SSH
#            stick), then:  cd sidekick-addin && sh install.sh
#            It copies the files to /data/mpc-addins/sidekick-addin/, adds
#            panel.so to MPC's LD_PRELOAD (extended, never replaced) and
#            restarts MPC.

CC_HOST ?= gcc
CFLAGS  ?= -O2 -Wall -Wextra -fPIC
DEVFLAGS = $(CFLAGS) -fno-stack-protector -pthread
DOCKER  ?= docker

all: aarch64

aarch64: panel.c
	mkdir -p build-aarch64
	$(DOCKER) run --rm --platform linux/arm64 -v "$(CURDIR)":/w -w /w \
		gcc:14-bookworm gcc -shared $(DEVFLAGS) -o build-aarch64/panel.so panel.c -lm

aarch64-cc: panel.c
	mkdir -p build-aarch64
	aarch64-linux-gnu-gcc -shared $(DEVFLAGS) -o build-aarch64/panel.so panel.c -lm

clean:
	rm -rf build-aarch64 build-host

.PHONY: all aarch64 aarch64-cc host-test clean
