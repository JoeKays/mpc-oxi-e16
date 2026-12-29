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
#   mode-sync/                the optional prebuilt device pieces for the
#                             Q-Link mode sync (v1.5.0): panel add-in
#                             package + our bridge .so + a README quickstart
#   output-recorder/          the optional Live Output Recorder
#                             (v1.4.0): live-output-recorder.so + installer pair + a README
#                             quickstart
#   track-recorder/             the optional prebuilt Live Track Recorder VST2 insert
#                             (v1.5.0): per-track/submix/return VU + a README
#                             quickstart
#   OXIE16Setup/              the one-tap MPC 3.11 Launcher installer (v1.6.0,
#                             assembled by scripts/pack-launcher.sh)
#   editor/                   the mapping editor to open on a computer (v1.7.0)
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
# the editor for a computer without an MPC (the MPC serves the same files itself)
mkdir -p "$rel/editor"
cp editor/web/* "$rel/editor/"
# optional device pieces for the Q-Link mode sync (v1.5.0): prebuilt,
# so a user needs no docker — only scp and install.sh. The .so files are
# local build artifacts (gitignored like build/): a tree without them
# packs the zip without this folder, the maintainer's clobber upload
# completes it, exactly like the signed pair
if [ -f tools/sidekick-addin/panel.so ]; then
  mkdir -p "$rel/mode-sync/sidekick"
  cp tools/sidekick-addin/panel.so tools/sidekick-addin/sidekick.conf \
     tools/sidekick-addin/addin.manifest tools/sidekick-addin/mpc-plugin.json \
     tools/sidekick-addin/install.sh tools/sidekick-addin/uninstall.sh \
     tools/sidekick-addin/addin-lib.sh "$rel/mode-sync/sidekick/"
  cp tools/sidekick-addin/QUICKSTART.md "$rel/mode-sync/README.md"
else
  echo "pack-release: no mode-sync binaries in tools/ — packing without the mode-sync folder (optional)" >&2
fi
# optional VU metering add-in (v1.4.0): prebuilt live-output-recorder.so (local build
# artifact, gitignored like build/), so a user needs no docker. Same guard
# pattern as the mode-sync folder: a tree without the .so packs the zip
# without this folder, the maintainer's clobber upload completes it
if [ -f output-recorder/build-aarch64/live-output-recorder.so ]; then
  mkdir -p "$rel/output-recorder"
  cp output-recorder/build-aarch64/live-output-recorder.so output-recorder/addin.manifest \
     output-recorder/mpc-plugin.json output-recorder/install.sh \
     output-recorder/uninstall.sh output-recorder/addin-lib.sh "$rel/output-recorder/"
  cp output-recorder/QUICKSTART.md "$rel/output-recorder/README.md"
else
  echo "pack-release: no live-output-recorder.so in output-recorder/build-aarch64 — packing without the metering folder (optional)" >&2
fi
# optional per-track VU meter INSERT (v1.5.0): the prebuilt Live Track Recorder
# VST2 plugin. A local build artifact under track-recorder/build
# (gitignored like build/), so a user needs no SDK and no docker. Same
# guard pattern as the folders above: a tree without the built plugin
# packs the zip without this folder, the maintainer's clobber upload
# completes it
if [ -f "track-recorder/build/JoeKays - VST - Track Rec/VST/live-track-recorder-arm64.so" ]; then
  mkdir -p "$rel/track-recorder"
  cp -r "track-recorder/build/JoeKays - VST - Track Rec" "$rel/track-recorder/"
  cp track-recorder/QUICKSTART.md "$rel/track-recorder/README.md"
else
  echo "pack-release: no built Live Track Recorder in track-recorder/build — packing without the track-recorder folder (optional)" >&2
fi
# the one-tap MPC 3.11 Launcher installer (v1.6.0): always re-assembled from
# the same artifacts as the folders above, so it can never ship a stale pair.
# CI has no signed pair and packs without it; on the maintainer's machine a
# failing pack-launcher.sh aborts the release
if [ -f build/trackmap/OXIE16.lua ] && [ -f build/trackmap/OXIE16.ini ]; then
  bash scripts/pack-launcher.sh
  cp -r release/launcher "$rel/OXIE16Setup"
  # the same add-ins for an installation by hand
  mkdir -p "$rel/mode-sync"; cp -r release/launcher/pkg/live-library release/launcher/pkg/live-web-server "$rel/mode-sync/"
  mkdir -p "$rel/web"; cp -r release/launcher/pkg/e16layout "$rel/web/"
  cmp "$rel/OXIE16.lua" "$rel/OXIE16Setup/pkg/OXIE16.lua"
  # and mixer and clips by hand: WebMixer/ for Devices; web/ has the pages for the add-ins folder
  mkdir -p "$rel/mixer/WebMixer"; cp build/trackmap/WebMixer.lua build/trackmap/WebMixer.ini "$rel/mixer/WebMixer/"
  cp -r release/launcher/pkg/webmixer "$rel/web/"
else
  echo "pack-release: no signed pair in build/trackmap — packing without OXIE16Setup (launcher)" >&2
fi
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
