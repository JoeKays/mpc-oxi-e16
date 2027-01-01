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
#   add-ins/                  the parts that are projects of their own, for an installation by hand: library, web server,
#                             layout editor and both recorders, unchanged from their releases, with an INSTALL.md in each
#   OXIE16Setup/              the one-tap MPC 3.11 Launcher installer (v1.6.0,
#                             assembled by scripts/pack-launcher.sh)
#   OXIE16Uninstall/          the same way to remove everything, any version
#   templates/                default.json, the mapping in use without a file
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
if [ -f build/trackmap/OXIE16.lua ] && [ -f build/trackmap/OXIE16.ini ]; then
  cp build/trackmap/OXIE16.lua build/trackmap/OXIE16.ini "$rel/"
elif [ -f build/OXIE16.lua ] && [ -f build/OXIE16.ini ]; then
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
# the default mapping, as a starting point for the editor
mkdir -p "$rel/templates"
cp templates/default.json "$rel/templates/"
# the parts that are projects of their own, as their releases have them
python3 scripts/get-parts.py
mkdir -p "$rel/add-ins"
for p in build/parts/*/; do cp -r "${p}package" "$rel/add-ins/$(basename "$p")"; done
cp tools/addin-installer/QUICKSTART.md "$rel/add-ins/README.md"
# the one-tap MPC 3.11 Launcher installer (v1.6.0): always re-assembled from
# the same artifacts as the folders above, so it can never ship a stale pair.
# CI has no signed pair and packs without it; on the maintainer's machine a
# failing pack-launcher.sh aborts the release
if [ -f build/trackmap/OXIE16.lua ] && [ -f build/trackmap/OXIE16.ini ]; then
  bash scripts/pack-launcher.sh
  cp -r release/launcher "$rel/OXIE16Setup"
  cmp "$rel/OXIE16.lua" "$rel/OXIE16Setup/pkg/OXIE16.lua"
else
  echo "pack-release: no signed pair in build/trackmap — packing without OXIE16Setup (launcher)" >&2
fi
# the way out, for every version. Upload release/OXIE16Uninstall.zip to every release too, the README sends people to the latest one
bash scripts/pack-uninstaller.sh release
cp -r release/OXIE16Uninstall "$rel/"
# the working tree can carry CRLF line endings (Windows checkout); strip
# a trailing CR before matching so the tag compare and the section guard
# work either way (a CRLF tree used to yield an EMPTY notes file)
awk -v t="## ${tag}" '
  { sub(/\r$/, "") }
  $0 == t { on = 1; print; next }
  on && /^## v/ { exit }
  on { print }
' CHANGELOG.md > "$rel/docs/RELEASE_NOTES.md"
# sums last, written from the archive root, so they cover every packed
# file — the pair in the complete zip, RELEASE_NOTES.md included — but
# never themselves. NUL-delimited end to end: the v1.5.0 track-recorder
# folder is "JoeKays - VST - Track Rec" and plain xargs splits its
# paths at every space (the v1.5.0 first-run lesson)
( cd "$rel" && find . -type f ! -name 'SHA256SUMS.txt' -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS.txt )
# PRIVACY GATE (the v1.0.1 lesson: personal references shipped inside the
# release docs): before anything is zipped, every packed file is grepped
# against the LOCAL pattern list privacy-patterns (gitignored, like the
# salt it never enters the repo; copy it from privacy-patterns.example
# and add your own identifiers, one per line). A hit ABORTS the pack --
# scrub the source files and re-run. No pattern file = a loud warning,
# never a silent pass
if [ -f privacy-patterns ]; then
  pats=$(mktemp)
  grep -v '^[[:space:]]*$' privacy-patterns > "$pats"   # a blank pattern line would match EVERY line
  if hits=$(cd "$rel" && grep -rniF -f "$pats" . 2>/dev/null); then
    echo "pack-release: PRIVACY ABORT — personal identifiers in the packed files:" >&2
    echo "$hits" >&2
    rm -rf "$rel"
    rm -f "$pats"
    exit 1
  fi
  rm -f "$pats"
else
  echo "pack-release: WARNING — no privacy-patterns file, the privacy gate is OFF (copy privacy-patterns.example)" >&2
fi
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
