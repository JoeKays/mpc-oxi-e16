#!/usr/bin/env python3
"""Build the Live Track Recorder insert plugin (track-recorder) from the e16-main repo.

Wraps the official MPC plugin builder SDK (inmusic-software/mpc-plugin-builder-sdk,
MIT) so the whole build is ONE command run from e16-main — identical in
PowerShell and WSL/bash:

    python scripts/build-track-recorder.py [options] [-- SDK build.py args...]

Examples:
    python scripts\\build-track-recorder.py                  (PowerShell, full build)
    python3 scripts/build-track-recorder.py                  (WSL, full build)
    python scripts/build-track-recorder.py -- --target arm64  (single target)
    python scripts/build-track-recorder.py -- --verbose      (SDK verbose output)

What it does:
    1. Locates the SDK checkout. Default: sibling of this repo
       (<repo>/../mpc-plugin-builder-sdk). Override with --sdk PATH or the
       MPC_PLUGIN_SDK environment variable.
    2. Verifies the SDK export map exports the Lua-bridge symbols
       (oxie16_meter_*) and patches it if missing
       (idempotent, preserves line endings; see track-recorder/README.md).
    3. Runs the SDK build: <sdk>/tools/build.py <repo>/track-recorder
       with all args after `--` passed through (--target, --toolchain,
       --zig, --debug, --no-ui, --no-validate, --define, --verbose).
       The zig toolchain is fetched automatically on first use (needs network
       once); afterwards everything is cached in <sdk>/.sdk-tools/.
    4. Prints the output folder and the device deploy hint.

Output (written by the SDK, unchanged):
    <repo>/track-recorder/build/<Manufacturer> - VST - <Name>/
        VST/live-track-recorder-arm32.so, VST/live-track-recorder-arm64.so, plugin.json,
        version.xml
    That whole folder is what gets copied to the "VST2 Plugins" folder on a
    drive. The MPC Live III uses the arm64 build. track-recorder/build/
    is gitignored (build/ pattern in .gitignore).
"""

import json
import os
import re
import subprocess
import sys

BRIDGE_SYMBOLS = "oxie16_meter_read; oxie16_meter_assign; oxie16_meter_rec; oxie16_meter_vst"


def log(msg):
    print(msg)


def fail(msg):
    print("ERROR: %s" % msg)
    sys.exit(1)


def main(argv):
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    project = os.path.join(repo, "track-recorder")
    if not os.path.isdir(project):                       # in its own repository: this file is build.py next to plugin.json
        repo = project = os.path.dirname(os.path.abspath(__file__))

    # --- Parse our own args; everything after `--` goes to the SDK build. ---
    sdk = os.environ.get(
        "MPC_PLUGIN_SDK",
        os.path.join(os.path.dirname(os.path.abspath(repo)), "mpc-plugin-builder-sdk"),
    )
    sdk_args = []
    i = 0
    only_sdk_args = False
    while i < len(argv):
        a = argv[i]
        if not only_sdk_args and a == "--":
            only_sdk_args = True
        elif not only_sdk_args and a == "--sdk":
            i += 1
            if i >= len(argv):
                fail("--sdk needs a path")
            sdk = argv[i]
        elif not only_sdk_args and a.startswith("--sdk="):
            sdk = a.split("=", 1)[1]
        elif not only_sdk_args and a in ("-h", "--help"):
            print(__doc__)
            return 0
        else:
            sdk_args.append(a)
        i += 1

    # --- Sanity checks. ---
    build_py = os.path.join(sdk, "tools", "build.py")
    if not os.path.isfile(build_py):
        fail(
            "SDK not found at %s\n  Pass --sdk PATH or set MPC_PLUGIN_SDK to the "
            "mpc-plugin-builder-sdk checkout." % sdk
        )
    manifest_path = os.path.join(project, "plugin.json")
    if not os.path.isfile(manifest_path):
        fail("Plugin project not found at %s (expected plugin.json + src/)" % project)
    if not os.path.isdir(os.path.join(project, "src")):
        fail("No src/ folder in %s" % project)

    # --- exports.map: verify/patch the Lua-bridge exports (idempotent). ---
    exports_map = os.path.join(sdk, "tools", "exports.map")
    with open(exports_map, "rb") as fh:
        text = fh.read().decode("utf-8")
    if all(x in text for x in BRIDGE_SYMBOLS.split("; ")):
        log("[1/3] exports.map already exports the Lua bridge symbols")
    else:
        patched, n = re.subn(
            r"global:\s*VSTPluginMain;(?:\s*oxie16_\w+;)*",
            "global: VSTPluginMain; %s;" % BRIDGE_SYMBOLS,
            text,
            count=1,
        )
        if n != 1:
            fail(
                "Could not patch %s (unexpected content). Add '%s' to the global "
                "section by hand, see track-recorder/README.md."
                % (exports_map, BRIDGE_SYMBOLS)
            )
        with open(exports_map, "wb") as fh:
            fh.write(patched.encode("utf-8"))
        log("[1/3] patched %s (now exports %s)" % (exports_map, BRIDGE_SYMBOLS))

    # --- Run the SDK build with the absolute project path. ---
    cmd = [sys.executable, build_py, project] + sdk_args
    log("[2/3] running SDK build:")
    log("    %s" % subprocess.list2cmdline(cmd))
    rc = subprocess.call(cmd)
    if rc != 0:
        fail("SDK build failed with exit code %d" % rc)

    # --- Report the output folder + deploy hint. ---
    with open(manifest_path, "r", encoding="utf-8") as fh:
        manifest = json.load(fh)
    folder = "%s - VST - %s" % (manifest["manufacturer"], manifest["name"])
    out_dir = os.path.join(project, "build", folder)
    if not os.path.isdir(out_dir):
        fail("Build reported success but %s was not created" % out_dir)
    # --- "5/6 tracks armed": the SDK only knows fixed text, so the label is bound to its parameter here. As text, because the file
    #     has the same key twice in some objects, which a JSON parser would lose. ---
    tui = os.path.join(out_dir, "Plugin Skins", "TUI.json")
    if os.path.isfile(tui):
        with open(tui, "rb") as fh:
            text = fh.read().decode("utf-8")
        text, n = re.subn(r'"justification": "left",(\s*"case": "Original"\s*\},\s*)"type": "Text",\s*"handleName": "Data",\s*"text": "@(Parameter \d+)"',
                          r'"justification": "left verticallyCentred",\1"type": "Value", "handleName": "\2"', text)
        if n == 0 and "@Parameter" in text or n > 1:
            fail("Could not bind the label in %s" % tui)
        with open(tui, "wb") as fh:
            fh.write(text.encode("utf-8"))

    log("[3/3] done. Deployable plugin folder:")
    log("    %s" % out_dir)
    log("Deploy: copy that folder to the \"VST2 Plugins\" folder on a drive,")
    log("then insert \"Track Rec\" on the tracks you want to record.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
