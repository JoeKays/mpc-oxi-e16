#!/usr/bin/env bash
# scripts/pack-uninstaller.sh <folder> -- puts OXIE16Uninstall/ and OXIE16Uninstall.zip into it. Needs no built parts and no signature.
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:?usage: pack-uninstaller.sh <folder>}
d=$out/OXIE16Uninstall
rm -rf "$d"; mkdir -p "$d"
for f in scripts/uninstaller/launch.sh scripts/uninstaller/launcher.json scripts/uninstaller/README.md tools/addin-installer/addin-lib.sh LICENSE; do
    tr -d '\r' < "$f" > "$d/${f##*/}"        # BusyBox ash chokes on CRLF
done
sh -n "$d/launch.sh"
python3 - "$out" <<'PY'
import pathlib, sys, zipfile
out = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(out / "OXIE16Uninstall.zip", "w", zipfile.ZIP_DEFLATED) as z:
    for f in sorted((out / "OXIE16Uninstall").iterdir()):
        z.write(f, "OXIE16Uninstall/" + f.name)
PY
echo "packed $out/OXIE16Uninstall.zip"
