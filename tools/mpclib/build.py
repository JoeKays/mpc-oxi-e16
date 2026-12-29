#!/usr/bin/env python3
"""Builds tools/mpclib/build/mpclib.so for the MPC (arm64, glibc 2.31 and up).

    python tools/mpclib/build.py [--sdk PATH]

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
    sdk = os.environ.get("MPC_PLUGIN_SDK") or os.path.join(os.path.dirname(ROOT), "mpc-plugin-builder-sdk")
    if argv[:1] == ["--sdk"] and len(argv) == 2:
        sdk = argv[1]
    elif argv:
        sys.exit(__doc__)
    path = os.path.join(sdk, "tools", "build.py")
    if not os.path.isfile(path):
        sys.exit("mpclib: no SDK at %s" % sdk)
    spec = importlib.util.spec_from_file_location("sdk_build", path)
    tool = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tool)
    target, cpu = tool.ARM_TARGETS["arm64"][:2]
    out = os.path.join(HERE, "build", "mpclib.so")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    cmd = tool.find_zig() + ["c++", "-target", target, "-mcpu=" + cpu, "-O2"] + tool.COMMON_FLAGS + [
        "-Wl,-z,nodelete",      # zig leaves the exit handlers of an unloaded library behind, and the scan runs in a thread of ours
        "-Wl,--gc-sections", "-Wl,-s", "-Wl,--version-script=" + os.path.join(HERE, "exports.map"),
        os.path.join(HERE, "src", "mpclib.cpp"), "-o", out, "-ldl", "-lpthread"]
    if subprocess.call(cmd) != 0:
        sys.exit("mpclib: the build failed")
    print("mpclib: %s, %d bytes" % (os.path.relpath(out, ROOT), os.path.getsize(out)))


if __name__ == "__main__":
    main(sys.argv[1:])
