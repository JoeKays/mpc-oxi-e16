# live-output-recorder build (run in WSL)
#
# host-test: x86_64 self-test, needs nothing but gcc (no Lua, no cross
#            toolchain, no docker). Gate for any device install.
# aarch64:   the .so for MPC Gen2, built like tools/live-library: in the
#            gcc:14-bookworm arm64 docker image, with -fno-stack-protector
#            (the MPC processes must not need __stack_chk_* symbols).
#            If this dies with "exec format error": the WSL kernel has no
#            arm64 emulation registered. Fix once per docker update:
#              docker run --privileged --rm tonistiigi/binfmt --install arm64
# aarch64-cc: alternative if you have the plain cross toolchain installed
#            (sudo apt install gcc-aarch64-linux-gnu).
#
# install:   after `make aarch64`, copy this folder to the device (scp or SSH
#            stick), then:  cd live-output-recorder && sh install.sh
#            It copies the files to /data/mpc-addins/live-output-recorder/, adds
#            live-output-recorder.so to MPC's LD_PRELOAD (extended, never replaced) and
#            restarts MPC.

CC_HOST ?= gcc
CFLAGS  ?= -O2 -Wall -Wextra -fPIC
DEVFLAGS = $(CFLAGS) -fno-stack-protector -pthread
DOCKER  ?= docker

all: aarch64

aarch64: meter.c alsa_abi.h oxie16_rec.h oxie16_button.h oxie16_flac.h
	mkdir -p build-aarch64
	$(DOCKER) run --rm --platform linux/arm64 -v "$(CURDIR)":/w -w /w \
		gcc:14-bookworm gcc -shared $(DEVFLAGS) -o build-aarch64/live-output-recorder.so meter.c -lm

aarch64-cc: meter.c alsa_abi.h oxie16_rec.h oxie16_button.h oxie16_flac.h
	mkdir -p build-aarch64
	aarch64-linux-gnu-gcc -shared $(DEVFLAGS) -o build-aarch64/live-output-recorder.so meter.c -lm

host-test: meter.c alsa_abi.h oxie16_rec.h oxie16_button.h oxie16_flac.h test_meter.c test_button.c test_rec.c
	mkdir -p build-host
	$(CC_HOST) $(CFLAGS) -shared -o build-host/live-output-recorder.so meter.c -lm
	$(CC_HOST) $(CFLAGS) -o build-host/test_meter test_meter.c
	LD_PRELOAD=$(CURDIR)/build-host/live-output-recorder.so $(CURDIR)/build-host/test_meter
	$(CC_HOST) $(CFLAGS) -shared -DFAKE -o build-host/libfake.so test_button.c -lpthread
	$(CC_HOST) $(CFLAGS) -o build-host/test_button test_button.c -Lbuild-host -lfake -Wl,-rpath,$(CURDIR)/build-host -ldl
	LD_PRELOAD=$(CURDIR)/build-host/live-output-recorder.so $(CURDIR)/build-host/test_button
	$(CC_HOST) $(CFLAGS) -shared -DFAKE -o build-host/libfakepcm.so test_rec.c
	$(CC_HOST) $(CFLAGS) -o build-host/test_rec test_rec.c -Wl,--no-as-needed -Lbuild-host -lfakepcm -Wl,-rpath,$(CURDIR)/build-host -ldl
	LD_PRELOAD=$(CURDIR)/build-host/live-output-recorder.so $(CURDIR)/build-host/test_rec

clean:
	rm -rf build-aarch64 build-host

.PHONY: all aarch64 aarch64-cc host-test clean
