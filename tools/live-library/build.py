#!/usr/bin/env python3
"""Builds tools/live-library/build/live-library.so for the MPC (arm64, glibc 2.31 and up).

    python tools/live-library/build.py [--sdk PATH]

Uses zig as the mpc-plugin-builder-sdk finds or installs it. The SDK is looked for next to this repository, or in $MPC_PLUGIN_SDK.
"""
import importlib.util
import os
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))


def main(argv):
    near = [os.path.join(p, "mpc-plugin-builder-sdk") for p in (os.path.dirname(HERE), os.path.dirname(ROOT))]
    sdk = os.environ.get("MPC_PLUGIN_SDK") or next((p for p in near if os.path.isdir(p)), near[0])
    if argv[:1] == ["--sdk"] and len(argv) == 2:
        sdk = argv[1]
    elif argv:
        sys.exit(__doc__)
    path = os.path.join(sdk, "tools", "build.py")
    if not os.path.isfile(path):
        sys.exit("live-library: no SDK at %s" % sdk)
    spec = importlib.util.spec_from_file_location("sdk_build", path)
    tool = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tool)
    target, cpu = tool.ARM_TARGETS["arm64"][:2]
    out = os.path.join(HERE, "build", "live-library.so")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    cmd = tool.find_zig() + ["c++", "-target", target, "-mcpu=" + cpu, "-O2"] + tool.COMMON_FLAGS + [
        "-Wl,-z,nodelete",      # zig leaves the exit handlers of an unloaded library behind, and the scan runs in a thread of ours
        "-Wl,--gc-sections", "-Wl,-s", "-Wl,--version-script=" + os.path.join(HERE, "exports.map"),
        os.path.join(HERE, "src", "live-library.cpp"), "-o", out, "-ldl", "-lpthread"]
    if subprocess.call(cmd) != 0:
        sys.exit("live-library: the build failed")
    print("live-library: %s, %d bytes" % (os.path.relpath(out, HERE), os.path.getsize(out)))


if __name__ == "__main__":
    main(sys.argv[1:])
