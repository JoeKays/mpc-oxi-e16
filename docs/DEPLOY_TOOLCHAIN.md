# Deploy toolchain and GitHub release process

## Overview

The two Lua scripts live as the single source of truth in the repo under
`src/` (MPC) and `script/` (E16). Deployment is a manual, on-device process
(custom firmware, no over-the-air path); the toolchain's job is to make every
deployment **verifiable** and every release **reproducible**.

```text
src/OXIE16.lua + script/e16mixer.lua ──check-balance.sh──▶ tag vX.Y.Z ──pack-release.sh──▶
GitHub Release (oxie16-vX.Y.Z.zip: root = 3 install files + SHA256SUMS; docs/ = source + docs)
──▶ gh release upload --clobber: complete zip (signed pair from build.sh)
                                    │
                                    ▼
        manual deploy: MPC service restart · E16 launcher reload
```

## Deploying the MPC script

1. Copy `src/OXIE16.lua` to the device's device-script location
   (e.g. `/data` staging, then into the launcher's device directory; the
   running copy observed in the field is
   `/nvme/MPC Documents/Devices/OXIE16/OXIE16.lua`).
2. **Re-sign the file (sha256 + salt).** The launcher refuses to load an
   unsigned or stale-signature script. The scheme matches the reference
   implementations: SHA-256 over the file plus a 36-character salt; the salt's
   offset in the firmware image is documented there (offset `0x5287C10`).
   Use your existing signing tool — the repo's `build.sh` and
   `tools/sign_script.py` implement the scheme; the salt is
   device/firmware-specific and must not be committed to this repo.
3. The accompanying `.ini` must have `scriptVersion` **exactly** `"1.0"` and
   the `input=`/`output=` lines for the E16 MIDI ports. A wrong version makes
   the loader fail *silently*; missing port lines make the script load but
   send into the void.
4. Restart the service: `systemctl restart acvs` (`az01-launch-MPC` is the
   process name the journal shows, not the unit).
5. Watch the log: `journalctl -u acvs -f | grep OXIE16`.

**Always restart the MPC service after the E16 reboots or visits
USB-storage mode.** The output port is bound at service start
(LIMITATIONS L6) and `failed=0` is not evidence of a working link.

## Installing the e16-launcher firmware

The E16 side runs on the community
[e16-launcher](https://github.com/charlesvestal/e16-sdk-examples) firmware,
in the version of the fork [JoeKays/e16-sdk-examples](https://github.com/JoeKays/e16-sdk-examples)
(16 scene pages, `controller.setPage`, `page.setPageName`)
(Lua 5.4 embedded, plus the `ring.*` per-LED API the renderer uses).

1. **Build the firmware** from the fork with the E16 SDK:
   `git submodule update --init --recursive`, then
   `cmake -S . -B build && cmake --build build` produces `build/launcher.bin`
   (`.hex` and `.syx` next to it). Cross-compiler setup: the launcher repo's
   Quick start.
2. **First flash** (stock firmware on the E16): with the E16 powered off,
   hold encoders 15 and 16 and press Shift to power on. The device shows up
   as "OXI E16 FW Update"; `tools/reflash.sh build/launcher.bin` uploads it.
3. **Later flashes**: `tools/reflash.sh build/launcher.bin` alone reboots the
   running launcher into the bootloader, uploads, and waits for it to come
   back; Shift + hold encoder 16 for 2 s enters the bootloader by hand.
4. **Load the mixer script**: in disk mode copy `script/e16mixer.lua` into
   `/scripts` on the E16, eject, and start it from the launcher menu.

Pitfalls we hit in the field:

- **Restart the MPC service after every E16 reboot, flash or script reload**
  (`systemctl restart acvs`). The MPC binds its MIDI output port
  at service start (LIMITATIONS L6) and `failed=0` is not evidence of a
  working link.
- The E16's MIDI input races the boot: the state burst of the first page
  entry can be lost. The mixer self-heals (periodic resends, ~2.5 s), but the
  restart order above is what prevents it.
- The launcher's title buffer is 15 characters (`g_title[16]`): a longer
  title throws on the device. The mixer stays inside that budget; keep it in
  mind when editing the E16 script.
- Verify after install: the title shows the page name (not `NO MPC`) and the
  slots fill within ~320 ms of a page entry.

## Deploying the E16 script

1. Load `script/e16mixer.lua` through the e16-launcher's script loading
   mechanism.
2. No signing step is required for the E16 side; a reload is enough.
3. Verify on the E16: the title shows the page name (not `NO MPC`), and the
   slots fill within ~320 ms of a page entry (the drip sweep).

## Deploying the mode-sync pieces (v1.5.0, optional, once per device)

The Q-Link mode sync needs two device pieces that the MPC script alone
cannot provide. Both live in the repo as source and ship prebuilt in
the release zip's `mode-sync/` folder.

1. **The add-ins `live-library` and `live-web-server`** (`scripts/pack-addin.sh`): the library `live-library.so`
   (`tools/live-library`), and the web server. Run `sh install.sh -y` in
   both folders. Without the library there are no mapped pages, no mode sync and no
   web page; the built-in pages work.
2. **The vendored Sidekick panel add-in** (`tools/sidekick-addin/`:
   their `panel.c`, MIT, byte-exact; only `addin.manifest` is trimmed —
   no relay, no web server, no extra controller script) is installed
   through the shared Open MPC installer, which registers the .so in
   the acvs service's LD_PRELOAD drop-in and restarts MPC. Ship
   `panel.so sidekick.conf addin.manifest mpc-plugin.json install.sh
   uninstall.sh addin-lib.sh` to a temporary folder and run
   `sh install.sh -y` there, but never over an installed Sidekick
   (`/data/mpc-addins/sidekick/panel.so` exists: skip this step) (needs Developer Mode for root SSH; MPC's
   live III root filesystem is read-only, so the drop-in lands in /run).
3. **Reboot persistence:** install the community `addin-restore` patch
   (open-mpc/mpc-vst-plugins, Plugin Manager > patches, or its
   `addin-restore-patch.sh`): its device script rewrites the /run
   drop-in at every MPC start and restarts MPC once, so power cycles
   need no SSH. Without it, re-run `install.sh -y` once after each
   reboot.
4. Verify: `/dev/shm/mpc-sidekick/panel.json` appears (add-in alive), the
   E16 page switch logs `qlink mode N: pressed its mode button` in
   `journalctl -u acvs`, and the MPC's mode tile matches the E16 page.
   The QEMU stand-in for all of this is `tools/oxie16-mode-daemon.sh`.

## Verification gates before every deploy

### 1. Balance check (syntax-block gate)

Lua's error messages on the device are terse; this gate catches unbalanced
`function`/`if`/`do`/`end` blocks before flashing:

```sh
#!/bin/sh
# check-balance.sh — block balance for the Lua scripts: counts the
# block-opening keywords (function, if, do) against `end`, char-wise, with
# comments and strings stripped first. A naive regex/grep count eats string
# content ("if" inside a string literal, "end" inside a comment) and
# undercounts; this walks the source character by character and matches
# static_check.py's independent balance checker.
# Usage: scripts/check-balance.sh src/OXIE16.lua script/e16mixer.lua [more.lua ...]

count_one() {
  awk '
  BEGIN { f = 0; i = 0; d = 0; e = 0; st = "code"; tok = "" }
  function flush() {
    if (tok == "function") f++
    else if (tok == "if") i++
    else if (tok == "do") d++
    else if (tok == "end") e++
    tok = ""
  }
  {
    line = $0 "\n"
    n = length(line)
    p = 1
    while (p <= n) {
      c = substr(line, p, 1)
      c2 = substr(line, p, 2)
      c4 = substr(line, p, 4)
      if (st == "code") {
        if (c4 == "--[[") { flush(); st = "blockcom"; p += 4; continue }
        if (c2 == "--")  { flush(); st = "linecom"; p += 2; continue }
        if (c == "\"" || c == "\x27") { flush(); q = c; st = "str"; p++; continue }
        if (c2 == "[[")  { flush(); st = "longstr"; p += 2; continue }
        if (c ~ /[A-Za-z0-9_]/) { tok = tok c; p++; continue }
        flush()
        p++
      } else if (st == "str") {
        if (c == "\\") { p += 2; continue }
        if (c == q) { st = "code" }
        p++
      } else if (st == "longstr") {
        if (substr(line, p, 2) == "]]") { st = "code"; p += 2; continue }
        p++
      } else if (st == "linecom") {
        p = n + 1
      } else if (st == "blockcom") {
        if (substr(line, p, 4) == "]]") { st = "code"; p += 4; continue }
        if (substr(line, p, 2) == "]]") { st = "code"; p += 2; continue }
        p++
      }
    }
    if (st == "linecom") st = "code"
  }
  END {
    printf "%s: function=%d if=%d do=%d end=%d -> %d vs %d, diff %d\n",
      FILENAME, f, i, d, e, f + i + d, e, (f + i + d) - e
    if (f + i + d != e) exit 1
  }
  ' "$1"
}

rc=0
for f in "$@"; do
  count_one "$f" || rc=1
done
exit $rc
```

Usage: `scripts/check-balance.sh src/OXIE16.lua script/e16mixer.lua`
(the script strips the Markdown frontmatter of the working copies via the
`---` guard). This gate is mandatory in CI and before any manual deploy.

**The gate does not catch scope errors.** A bare identifier that accidentally
resolves to a device-global (the `q` page-entry crash, LIMITATIONS L15) passes
the balance check — deploy verification below exists for exactly that class.

### 2. Deploy sanity check (line-number spot check)

Crash tracebacks quote file line numbers. After deploying, trigger one
Q-page entry and compare a traceback's line number against the repo file: if
they do not match, the device runs a stale build.

### 3. Field-test checklist

Run the checklist in `USER_MANUAL.md` after both-device deploys.

## Versioning and CHANGELOG

- Versions are tagged `vX.Y.Z`: **X** breaks the wire protocol, **Y** changes
  behaviour, **Z** is fixes/docs.
- Every merge that changes `src/` or `script/` adds a `CHANGELOG.md` entry.
  Seeded with the v1.0.0 release entry (the repo's `CHANGELOG.md`):

```markdown
# Changelog

## v1.0.0

First public release. The MPC boot log identifies this build as
`mixer v2.0 V90 (protocol v3, CC only)`.

### Added
- 8-page mixer remote on the OXI E16: volume, pan and sends 1-4 for all 16
  tracks, with MPC fader-law value labels and `L50 ... C ... R50` pan labels.
- CC-only wire protocol v3 over 16+1 MIDI channels; 20 ms tick loops on both
  sides, MPC-side drip sweep (one slot per tick, ~320 ms per full page).
- Q-Link page: full range per turn, press+turn fine mode (1/8), push toggles
  booleans, enum cycling with a probe ladder for parameters that ignore writes.
- Thematic Q-Link colours: name-word grouping into a fixed 12-colour palette,
  assigned in first-appearance order, collision-free per page.
- Per-LED RGB ring renderer (`ring.*`): value arcs in the track/parameter
  colour, dim zero mark, bipolar pan ring, red overload flashes, dark rings
  for unassigned Q-Links.
- E16 display model: 4-character slot labels, rate-limited 12-char
  full-name/full-value transport, compact title line within the 15-character
  title budget.
- EV MODE gate with 3-click hysteresis (DADSR / LOOP / ONE-SHOT).
- Offline test suite: block balance, static contract checks, behaviour tests
  against mocked MPC and e16-launcher APIs; CI runs all of it.

### Known issues
- See docs/LIMITATIONS.md; findings pending device evidence carry `[p?]`
  tags and are not treated as fixed.
```

## Release packing

```bash
#!/usr/bin/env bash
# scripts/pack-release.sh — pack a tag into ONE distributable zip.
#
# GitHub names release assets by basename, so the release is a single
# archive, oxie16-<tag>.zip. The archive root holds ONLY what a user
# installs — the three ready-to-install files — plus SHA256SUMS.txt so
# `sha256sum -c` runs from the archive root; everything else a user
# reads but never installs lives in docs/:
#
#   OXIE16.lua + OXIE16.ini   the signed MPC pair (present when this runs on
#                             the maintainer's machine: build/ never enters
#                             the repo and CI has no salt to sign with)
#   e16mixer.lua              the E16 script, ready to install as-is
#   SHA256SUMS.txt            checksums over every packed file but itself
#   docs/                     README, LICENSE, CHANGELOG, docs/*.md,
#                             RELEASE_NOTES.md, and the readable source as
#                             OXIE16-source.lua (own name: the installable
#                             OXIE16.lua would collide in a flat list)
#
# Flow: CI runs this and uploads the (still pairless) zip with the release;
# the maintainer re-runs it LOCALLY after ./build.sh and clobbers the same
# asset with the complete zip:
#   scripts/pack-release.sh vX.Y.Z
#   gh release upload vX.Y.Z release/oxie16-vX.Y.Z.zip --clobber
set -euo pipefail
tag="${1:?usage: pack-release.sh vX.Y.Z}"
rel="release/${tag}"
zip="release/oxie16-${tag}.zip"

# fresh staging dir: a previous (flat-layout) run must not leak stale files
rm -rf "$rel"
mkdir -p "$rel/docs"
# E16 side: ready to install as-is (one of the three root files)
cp script/e16mixer.lua "$rel/"
# the signed MPC pair joins the root when present (maintainer machine);
# CI packs the repo-only zip that the maintainer's clobber upload replaces
if [ -f build/OXIE16.lua ] && [ -f build/OXIE16.ini ]; then
  cp build/OXIE16.lua build/OXIE16.ini "$rel/"
else
  echo "pack-release: no signed pair in build/ — packing without it (the maintainer's clobber upload completes the zip)" >&2
fi
# everything a user reads but never installs goes into docs/;
# the source ships under its own name because the installable
# OXIE16.lua would collide in a flat list
cp src/OXIE16.lua "$rel/docs/OXIE16-source.lua"
cp README.md LICENSE CHANGELOG.md "$rel/docs/"
cp docs/*.md "$rel/docs/"
awk -v t="## ${tag}" '
  $0 == t { on = 1; print; next }
  on && /^## v/ { exit }
  on { print }
' CHANGELOG.md > "$rel/docs/RELEASE_NOTES.md"
# sums last, written from the archive root, so they cover every packed
# file — the pair in the complete zip, RELEASE_NOTES.md included — but
# never themselves
( cd "$rel" && find . -type f ! -name 'SHA256SUMS.txt' | sort | xargs sha256sum > SHA256SUMS.txt )
# zip via python3 stdlib: no zip binary needed (Windows machines have none)
python3 - "$rel" "$zip" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zf:
    for root, dirs, files in os.walk(src):
        for name in sorted(files):
            path = os.path.join(root, name)
            zf.write(path, os.path.relpath(path, src))
PY
echo "packed $zip — create or complete the GitHub release:"
echo "  gh release upload \"$tag\" \"$zip\" --clobber   (notes file: $rel/docs/RELEASE_NOTES.md)"
```

The release is ONE zip asset, `oxie16-<tag>.zip` (GitHub names release
assets by basename; one archive reads cleaner than a dozen loose files, and
GitHub adds its own auto-generated source-code archives next to it). The
zip root holds only the three install files plus `SHA256SUMS.txt`, so a
user unpacks straight into place without clutter and runs `sha256sum -c`
from the archive root; the readable source ships in `docs/` as
`OXIE16-source.lua` because the installable `OXIE16.lua` would collide in
a flat list.

The **signed MPC pair does not live in the repo** — the salt is
firmware-specific and never committed, so CI cannot build or verify it.
The zip flow is therefore:

1. `./build.sh` locally (its own gates run there: the luac syntax check and
   `tools/check-ini.sh` on template and artifact).
2. Tag and push; CI runs `pack-release.sh` without the pair and creates (or
   updates) the release with that zip.
3. Re-run the pack locally — now it includes the pair — and clobber the
   same asset:

   ```sh
   scripts/pack-release.sh vX.Y.Z
   gh release upload vX.Y.Z release/oxie16-vX.Y.Z.zip --clobber
   ```

`SHA256SUMS.txt` (at the zip root) covers every packed file but itself,
the pair included in the complete zip. Between CI creating the release and your clobber upload,
the zip briefly lacks the MPC pair — a fresh build before tagging plus a
prompt upload is the discipline. Both the release creation and the upload
are idempotent (`gh release view || create`, `--clobber`).

`gh` is not preinstalled on Windows: `winget install --id GitHub.cli` plus a
one-time `gh auth login` enables the flow above; without it, the browser
works too (edit the release in the web UI, remove the pairless zip asset,
drag the complete one in).

## CI (GitHub Actions)

```yaml
# .github/workflows/ci.yml
name: ci
on:
  # No paths filter, on purpose: a bare tag push (git push origin vX.Y.Z)
  # carries no changed files, and a paths filter would skip the WHOLE
  # workflow — tests and the release job alike. CI is cheap; a skipped
  # release is not.
  push:
  pull_request:
jobs:
  tests:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Install Lua 5.4 and luacheck
        run: sudo apt-get update && sudo apt-get install -y lua5.4 lua-check
      - name: Syntax-block balance gate
        run: bash scripts/check-balance.sh src/OXIE16.lua script/e16mixer.lua
      - name: Offline test suite (mocked MPC and E16 APIs)
        run: lua5.4 tests/test_mpc.lua && lua5.4 tests/test_e16.lua
      - name: Static contract checks
        run: python3 tests/static_check.py src/OXIE16.lua script/e16mixer.lua
      - name: luacheck (unexpected globals are the bare-q class)
        run: luacheck src/OXIE16.lua script/e16mixer.lua
  release:
    if: startsWith(github.ref, 'refs/tags/v')
    needs: tests
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - uses: actions/checkout@v4
      - name: Pack release (source, E16 script, docs)
        run: bash scripts/pack-release.sh "${GITHUB_REF_NAME}"
      - name: Create or update the GitHub release
        run: |
          # idempotent: force-pushed/re-created tags must not dead-end here.
          # This zip still lacks the signed MPC pair (the salt is not in CI);
          # the maintainer clobbers the same asset with the complete zip
          # right after: gh release upload vX.Y.Z release/oxie16-vX.Y.Z.zip --clobber
          if gh release view "${GITHUB_REF_NAME}" >/dev/null 2>&1; then
            gh release upload "${GITHUB_REF_NAME}" "release/oxie16-${GITHUB_REF_NAME}.zip" --clobber
          else
            gh release create "${GITHUB_REF_NAME}" "release/oxie16-${GITHUB_REF_NAME}.zip" \
              --title "${GITHUB_REF_NAME}" \
              --notes-file release/"${GITHUB_REF_NAME}"/docs/RELEASE_NOTES.md
          fi
        env:
          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
```

## Repo hygiene

- `.gitignore`: ignore `release/`, `*.sign`, `salt*`, device backups
  (`.ini` files contain device-specific port names — commit a template, not
  the live one) and all of `build/` — the signed artifacts never enter the
  repo; they reach users only through the release upload.
- The build and signing chain (`build.sh`, `tools/`) ships with the repo;
  the salt source does not. The salt is read at run time from the deployer's
  own MPC binary (`MPC_BIN`) or the `MPC_SALT` variable, and firmware images
  are gitignored (see CONTRIBUTING.md).
- `LICENSE`: MIT, copyright the project authors.
- Keep the working copies' frontmatter out of the shipped files: the repo
  files start at the first Lua line; `check-balance.sh` tolerates both shapes.
- Reference evidence: when documenting a workaround, cite the field log or
  the reference repo finding in the CHANGELOG entry. Findings without evidence
  get `[p?]` and are not treated as fixed.
