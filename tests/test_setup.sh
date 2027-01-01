#!/usr/bin/env bash
# tests/test_setup.sh <folder with OXIE16Setup and OXIE16Uninstall> -- installs the packed setup, with the real parts, in a scratch root, compares
# every file with e16layout/build.txt, as the log page on the MPC does, and uninstalls it again.
set -u
P=$(cd "${1:?usage: test_setup.sh <folder>}" && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; D=$T/root; A=$D/data/mpc-addins; pass=0; bad=0
check() { local what="$1"; shift; if "$@"; then pass=$((pass+1)); echo "PASS  $what"; else bad=$((bad+1)); echo "FAIL  $what"; fi; }
SH=sh; command -v busybox > /dev/null 2>&1 && SH="busybox ash"
cp -r "$P/OXIE16Setup" "$P/OXIE16Uninstall" "$T/"
R="$D/nvme/MPC Documents/Devices/Addin Restore"; mkdir -p "$T/bin" "$R" "$D/usr/lib/systemd/system" "$D/run/systemd/system" "$A"; touch "$R/addin_restore.lua" "$R/addin_restore.so"
printf '[Service]\nExecStart=/bin/true\n' > "$D/usr/lib/systemd/system/acvs.service"; printf '#!/bin/sh\n' > "$T/bin/systemctl"; chmod +x "$T/bin/systemctl"
go() { ( cd "$T/$1" && PATH="$T/bin:$PATH" OXIE16_TEST_ROOT="$D" AZ0X_SCRIPT_SRCDIR="$T/$1" ADDIN_INSTALL_TEST=1 SYSTEMD_ROOT="$D" ADDIN_MOUNTS=/dev/null MOCKBA_ROOTS="$T/none" MOCKBA_PRELOAD_FILE="$T/none/x" $SH launch.sh ); }
go OXIE16Setup; check "installed" grep -q "INSTALL OK" "$T/OXIE16Setup/STATUS.txt" || sed 's/^/      | /' "$T/OXIE16Setup/install.log"
n=0; while read -r sum file; do n=$((n+1)); [ "$(sha256sum < "$D$file" | cut -d' ' -f1)" = "$sum" ] || check "$file" false; done < <(tail -n +2 "$A/e16layout/build.txt")
check "all $n files of build.txt are in their place" test $n -gt 15 -a $bad = 0
for so in oxi-e16/oxi-e16 e16layout/live-web-e16 live-library/live-library live-web-server/live-web-server live-output-recorder/live-output-recorder; do check "$so.so is loaded" grep -rqs "LD_PRELOAD=.*$so.so" "$D/etc" "$D/run"; done
check "the server may run" test -x "$A/live-web-server/live-web-server"
go OXIE16Uninstall; check "uninstalled" grep -q "UNINSTALL OK" "$T/OXIE16Uninstall/STATUS.txt" || sed 's/^/      | /' "$T/OXIE16Uninstall/uninstall.log"
check "nothing is left" test -z "$(ls "$A" 2>/dev/null)$(ls "$D/nvme/VST2 Plugins")" -a ! -e "$D/nvme/MPC Documents/Devices/OXIE16"
check "nor in the list of MPC" sh -c "! grep -rhs LD_PRELOAD= '$D/etc' '$D/run' | grep -q mpc-addins"
echo "$pass passed, $bad failed"
[ $bad = 0 ]
