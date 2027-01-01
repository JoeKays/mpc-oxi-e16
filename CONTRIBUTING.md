# Contributing

Build, sign, verify, test: all of it runs offline, none of it needs the
devices until the final deploy.

## Build and sign the MPC artifact

    MPC_BIN=/path/to/your/MPC/binary ./build.sh

`build.sh` produces the two files that go into the MPC's device-script
directory:

- `build/OXIE16.lua`: the minified controller script
- `build/OXIE16.ini`: a signed copy of `src/OXIE16.ini.in`

These two stay **out of the repo on purpose** (`build/` is gitignored: the
salt never leaves your machine, and the repo stays source-only). They reach
users inside the single release zip. The full flow around a release:

    ./build.sh
    git tag -f vX.Y.Z && git push -f origin main && git push -f origin vX.Y.Z
    scripts/pack-release.sh vX.Y.Z
    gh release upload vX.Y.Z release/oxie16-vX.Y.Z.zip --clobber

CI creates the release with a still pairless `oxie16-vX.Y.Z.zip` (no salt in
CI); your local `pack-release.sh` run includes the freshly signed pair, and
the clobber upload replaces the CI zip with the complete one under the same
asset name. Upload promptly — in between, the zip lacks the MPC pair.

No `gh` installed (`winget install --id GitHub.cli` installs it, then
`gh auth login` once)? The browser works too: open the release in the web
UI, edit it, remove the pairless zip asset, and drag the freshly packed
`release/oxie16-vX.Y.Z.zip` in its place.

If the pair ever landed in the index by mistake, untrack it without touching
the files:

    git rm --cached build/OXIE16.lua build/OXIE16.ini

The checksum rule is `sha256(lua_bytes || salt)` with a 36-character salt.
`MPC_BIN` must point to your own MPC binary (the loader binary of your MPC
firmware); `tools/sign_script.py` extracts the salt from it at run time and
never writes or prints it. Alternatively export the salt in the `MPC_SALT`
environment variable. The salt is firmware-specific: firmware images
(`MPC-from-image` and the like) are gitignored and never committed.

### Obtaining MPC_BIN on Windows

The salt lives in the MPC's own loader binary. To extract it from an Akai
update image (example for 3.10.0 Gen2; newer updates are analogous):

1. Download the update image:
   https://cdn.inmusicbrands.com/Software/M310PCFIN26OCT/MPC-3.10.0-Gen2-update.img
2. Install 7-Zip.
3. `7z.exe x -t# MPC-3.10.0-Gen2-update.img -oout` leaves the files `1` and
   `2.xz` in `out\`.
4. Extract `2.xz` (result: a file `2`), then extract `2` (result: `1.ext`,
   `2.ext`, `3.ext`, `4`).
5. Extract `3.ext`; that unpacks the MPC image's file tree.
6. The loader binary is `\usr\bin\MPC`.

Point `MPC_BIN` at that file (a copy named `MPC-from-image` in the repo root
is gitignored). The salt derivation is proven for the MPC 3.10.0.49 Gen2
binary (tools/sign_script.py); verify any other firmware with
tools/verify_salt.py before trusting its signatures.

To verify your salt against Akai's shipped controller pairs, see
`tools/test-sign.sh` and `tools/verify_salt.py` (`XZT_DIR`).

`tools/check-ini.sh` is a hard gate against known device-loader regressions
in the `.ini`. If you change the accepted `scriptVersion` list, verify on
hardware first (install, reboot, check the journal for `<device>: loaded`)
and update this file in the same commit.

## The parts from other repositories

Live Library, Live Web Server, the layout editor and both recorders are projects of their own. Change them there. This repository takes their
releases in fixed versions: the list is in `scripts/get-parts.py`, which also fetches them into `build/parts/`. For a newer release change its line
there, then

    python3 scripts/get-parts.py && python3 tools/embed-libs.py
    bash scripts/build-all.sh

`build-all.sh` runs all tests, packs `build/INSTALL`, installs that in a scratch folder and removes it again.

## Checks before every push

    python3 scripts/get-parts.py && tests/run_tests.sh

runs all three offline layers: the block-balance gate, static contract
checks, and the behaviour tests against mocked MPC and e16-launcher APIs.
CI (`.github/workflows/ci.yml`) runs the same layers plus luacheck on the
two device scripts.

## Rules

- Every merge that changes `src/` or `script/` adds a `CHANGELOG.md` entry
  (tag `vX.Y.Z`: X breaks the wire protocol, Y changes behaviour, Z is
  fixes/docs).
- Parameter-class behaviour is device-verified before it is declared fixed;
  findings without evidence carry `[p?]` (docs/LIMITATIONS.md).
- The E16 side (`script/e16mixer.lua`) needs no signing; a launcher reload
  is enough.
