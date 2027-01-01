#!/usr/bin/env bash
# tests/test_launcher.sh -- runs scripts/launcher/launch.sh with the real
# add-in installer in a scratch root. No device, no root, no built binaries.
#   bash tests/test_launcher.sh
set -u
cd "$(dirname "$0")/.."
REPO=$PWD
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; bad=0
check() { local what="$1"; shift; if "$@"; then pass=$((pass+1)); echo "PASS  $what"; else bad=$((bad+1)); echo "FAIL  $what"; fi; }
SH=sh; command -v busybox >/dev/null 2>&1 && SH="busybox ash"   # the MPC's shell when available

mkdir -p "$T/bin"
printf '#!/bin/sh\necho "$@" >> "%s/systemctl.log"\n' "$T" > "$T/bin/systemctl"; chmod +x "$T/bin/systemctl"

fake_so() {   # file text: an ELF header check_so accepts (aarch64, little endian), then the text
    printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\003\000\267\000%s' "$2" > "$1"
}
addin_files() { tr -d '\r' < "$REPO/tools/addin-installer/$1" > "$2/$1"; }

setup() {   # name
    W="$T/$1"; D="$W/root"; L="$W/OXIE16Setup"; A="$D/data/mpc-addins"
    mkdir -p "$L/pkg/track-recorder/JoeKays - VST - Track Rec/VST" "$D/nvme/MPC Documents/Devices/Addin Restore" \
             "$D/usr/lib/systemd/system" "$D/run/systemd/system" "$A"
    printf '[Service]\nExecStart=/bin/true\n' > "$D/usr/lib/systemd/system/acvs.service"
    tr -d '\r' < scripts/launcher/launch.sh > "$L/launch.sh"
    echo lua > "$L/pkg/OXIE16.lua"; echo checksum=1 > "$L/pkg/OXIE16.ini"
    mkdir "$L/pkg/e16layout" "$L/pkg/oxie16"; echo moved > "$L/pkg/oxie16/web.conf"; echo editor > "$L/pkg/e16layout/web.conf"
    fake_so "$L/pkg/track-recorder/JoeKays - VST - Track Rec/VST/x.so" vst
    touch "$D/nvme/MPC Documents/Devices/Addin Restore/addin_restore.lua" "$D/nvme/MPC Documents/Devices/Addin Restore/addin_restore.so"
    local a
    for a in output-recorder:live-output-recorder:live-output-recorder.so: live-library:live-library:live-library.so: live-web-server:live-web-server:live-web-server.so: e16layout:e16layout:live-web-e16.so: oxi-e16:oxi-e16:oxi-e16.so:; do
        IFS=: read -r dir id so conf <<< "$a"
        mkdir -p "$L/pkg/$dir"
        for f in install.sh uninstall.sh addin-lib.sh mpc-plugin.json; do addin_files $f "$L/pkg/$dir"; done
        printf 'ADDIN_ID=%s\nADDIN_NAME="%s"\nADDIN_SO=%s\nADDIN_CONF=%s\n' "$id" "$id" "$so" "$conf" > "$L/pkg/$dir/addin.manifest"
        echo ADDIN_VERSION=1.10.0 >> "$L/pkg/$dir/addin.manifest"
        [ $dir != e16layout ] || echo 'ADDIN_FILES="web.conf"' >> "$L/pkg/$dir/addin.manifest"
        fake_so "$L/pkg/$dir/$so" "new-$id"
        [ $dir != live-web-server ] || { fake_so "$L/pkg/$dir/live-web-server" web; echo bind=127.0.0.1 > "$L/pkg/$dir/live-web-server.conf"; printf 'ADDIN_CONF=live-web-server.conf\nADDIN_FILES="live-web-server"\n' >> "$L/pkg/$dir/addin.manifest"; }
        [ -z "$conf" ] || echo "bind=127.0.0.1" > "$L/pkg/$dir/$conf"
    done
}
run() {
    : > "$T/systemctl.log"
    ( cd "$L" && PATH="$T/bin:$PATH" OXIE16_TEST_ROOT="$D" AZ0X_SCRIPT_SRCDIR="$L" ADDIN_INSTALL_TEST=1 \
      SYSTEMD_ROOT="$D" ADDIN_MOUNTS=/dev/null MOCKBA_ROOTS="$W/none" MOCKBA_PRELOAD_FILE="$W/none/x" $SH launch.sh )
    grep -q "INSTALL OK" "$L/STATUS.txt" || { sed 's/^/      | /' "$L/install.log"; }
}
sums() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 sha256sum); }
status_ok() { grep -q "INSTALL OK" "$L/STATUS.txt"; }
preloads() { grep -rhs "LD_PRELOAD=.*$1" "$D/etc" "$D/run" "$D/usr" | grep -q .; }
restarted_once() { [ "$(grep -c '^restart acvs' "$T/systemctl.log")" = 1 ]; }

echo "-- a new MPC"
setup fresh; run
check "fresh: install ok" status_ok
check "fresh: nothing of somebody else" test ! -e "$A/sidekick"
for x in live-output-recorder/live-output-recorder.so live-library/live-library.so live-web-server/live-web-server.so; do check "fresh: $x registered" preloads "$x"; done
check "fresh: the web server is installed and may run" test -x "$A/live-web-server/live-web-server"
check "fresh: the library is installed" cmp -s "$L/pkg/live-library/live-library.so" "$A/live-library/live-library.so"
check "fresh: no mixer, that is a project of its own" test ! -e "$A/webmixer" -a ! -e "$D/nvme/MPC Documents/Devices/WebMixer"
check "fresh: the layout editor" grep -qx editor "$A/e16layout/web.conf"
check "fresh: the add-in has its uninstaller" test -f "$A/live-library/uninstall.sh" -a -f "$A/live-web-server/uninstall.sh"
check "fresh: VST plugin copied" test -f "$D/nvme/VST2 Plugins/JoeKays - VST - Track Rec/VST/x.so"
check "fresh: exactly one MPC restart" restarted_once

echo "-- an add-in of somebody else (Sidekick) with user settings"
setup other; mkdir -p "$A/sidekick"
for f in install.sh uninstall.sh addin-lib.sh mpc-plugin.json; do addin_files $f "$A/sidekick"; done
printf 'ADDIN_ID=sidekick\nADDIN_NAME="MPC Sidekick"\nADDIN_SO=panel.so\nADDIN_CONF=sidekick.conf\nADDIN_FILES="sidekick relay.sh"\n' > "$A/sidekick/addin.manifest"
fake_so "$A/sidekick/panel.so" upstream; fake_so "$A/sidekick/sidekick" relay
printf '#!/bin/sh\n' > "$A/sidekick/relay.sh"; echo "bind=0.0.0.0 # mine" > "$A/sidekick/sidekick.conf"
( cd "$A/sidekick" && ADDIN_INSTALL_TEST=1 SYSTEMD_ROOT="$D" ADDIN_MOUNTS=/dev/null MOCKBA_ROOTS="$W/none" MOCKBA_PRELOAD_FILE="$W/none/x" PATH="$T/bin:$PATH" sh install.sh -y -n -t "$A/sidekick" >/dev/null 2>&1 )
check "other: it was loaded" preloads sidekick/panel.so
before=$(sums "$A/sidekick"); run; after=$(sums "$A/sidekick")
check "other: install ok" status_ok
check "other: every file and setting unchanged" test "$before" = "$after"
for x in sidekick/panel.so live-output-recorder/live-output-recorder.so live-library/live-library.so live-web-server/live-web-server.so; do check "other: $x registered" preloads "$x"; done

mixer() {   # the Live Web Mixer, from its own package or from a setup up to v2.1.1
    mkdir -p "$A/webmixer" "$D/nvme/MPC Documents/Devices/WebMixer"; echo mix > "$D/nvme/MPC Documents/Devices/WebMixer/WebMixer.lua"; echo page > "$A/webmixer/web.conf"
    for f in install.sh uninstall.sh addin-lib.sh mpc-plugin.json; do addin_files $f "$A/webmixer"; done; fake_so "$A/webmixer/live-web-mixer.so" mixer
    printf 'ADDIN_ID=webmixer\nADDIN_NAME="Live Web Mixer"\nADDIN_SO=live-web-mixer.so\nADDIN_CONF=\nADDIN_FILES="web.conf"\nADDIN_VERSION=0.2.1\n' > "$A/webmixer/addin.manifest"
    ( cd "$A/webmixer" && ADDIN_INSTALL_TEST=1 SYSTEMD_ROOT="$D" ADDIN_MOUNTS=/dev/null MOCKBA_ROOTS="$W/none" MOCKBA_PRELOAD_FILE="$W/none/x" PATH="$T/bin:$PATH" sh install.sh -y -n -t "$A/webmixer" >/dev/null 2>&1 )
}
echo "-- the Live Web Mixer is there already"
setup mixer; mixer; check "mixer: it was loaded" preloads webmixer/live-web-mixer.so
before=$(sums "$A/webmixer"; sums "$D/nvme/MPC Documents/Devices/WebMixer"); run; after=$(sums "$A/webmixer"; sums "$D/nvme/MPC Documents/Devices/WebMixer")
check "mixer: install ok" status_ok
check "mixer: every file unchanged" test "$before" = "$after"
for x in webmixer/live-web-mixer.so live-library/live-library.so live-web-server/live-web-server.so; do check "mixer: $x registered" preloads "$x"; done

old_addin() {   # library server conf: the add-in oxie16 as an older version left it, with the editor beside it
    mkdir -p "$A/oxie16"; cp "$L/pkg/live-library/"*.sh "$L/pkg/live-library/mpc-plugin.json" "$A/oxie16/"; fake_so "$A/oxie16/$1" old; fake_so "$A/oxie16/$2" old; echo x > "$A/oxie16/app.js"
    printf 'ADDIN_ID=oxie16\nADDIN_NAME="old"\nADDIN_SO=%s\nADDIN_CONF=%s\nADDIN_FILES="%s"\n' "$1" "$3" "$2" > "$A/oxie16/addin.manifest"
    [ -z "$3" ] || echo "bind=0.0.0.0" > "$A/oxie16/$3"
    ( cd "$A/oxie16" && ADDIN_INSTALL_TEST=1 SYSTEMD_ROOT="$D" ADDIN_MOUNTS=/dev/null MOCKBA_ROOTS="$W/none" MOCKBA_PRELOAD_FILE="$W/none/x" PATH="$T/bin:$PATH" sh install.sh -y -n -t "$A/oxie16" >/dev/null 2>&1 )
}
echo "-- update: library and server were one add-in"
for v in "bridge oxie16bridge.so oxie16web -" "test mpclib.so mpcweb mpcweb.conf"; do
    set -- $v; [ "$4" != - ] || set -- $1 $2 $3 ""
    setup $1; old_addin "$2" "$3" "$4"
    [ -z "$4" ] || echo "bind = 127.0.0.1   # mine" > "$A/oxie16/$4"
    check "$1: the old one was there" preloads "oxie16/$2"
    run; check "$1: install ok" status_ok
    check "$1: only the old address is left" test "$(ls "$A/oxie16")" = web.conf
    check "$1: also from the list" sh -c "! grep -rqs 'addins/oxie16/' '$D/etc' '$D/run'"
    [ -n "$4" ] && want=127.0.0.1 || want=0.0.0.0
    check "$1: who may open the pages" grep -qx "bind=$want" "$A/live-web-server/live-web-server.conf"
    echo bind=192.168.1.5 > "$A/live-web-server/live-web-server.conf"; run
    check "$1: an update keeps the setting" grep -qx bind=192.168.1.5 "$A/live-web-server/live-web-server.conf"
    for x in live-output-recorder/live-output-recorder.so live-library/live-library.so live-web-server/live-web-server.so; do check "$1: $x registered" preloads "$x"; done
done

echo "-- Addin Restore listed the other library of the old add-in"
setup listed; old_addin oxie16bridge.so mpclib.so ""
F=$(grep -rls LD_PRELOAD= "$D/etc" "$D/run" | head -n 1); sed -i 's#/oxie16/oxie16bridge.so#/oxie16/mpclib.so:/data/mpc-addins/other/other.so#' "$F"
check "listed: it was there" preloads oxie16/mpclib.so
run; check "listed: install ok" status_ok
check "listed: it is gone" sh -c "! grep -rqs 'addins/oxie16/' '$D/etc' '$D/run'"
check "listed: other add-ins stay" preloads /data/mpc-addins/other/other.so
for x in live-library/live-library.so oxi-e16/oxi-e16.so; do check "listed: $x registered" preloads "$x"; done

echo "-- another MIDI port"
setup port; O="$D/nvme/MPC Documents/Devices/OXIE16"; mkdir -p "$O"; printf 'input=My & | Port\r\noutput=Out\r\nchecksum=9\r\n' > "$O/OXIE16.ini"
printf 'input=E16\noutput=E16\nchecksum=1\n' > "$L/pkg/OXIE16.ini"; run
check "port: it stays, the checksum is the new one" test "$(cat "$O/OXIE16.ini" | tr '\n' ';')" = "input=My & | Port;output=Out;checksum=1;"
check "port: the add-in is registered" preloads oxi-e16/oxi-e16.so

echo "-- newer versions from the catalog"
setup newer; run
V="$D/nvme/VST2 Plugins/JoeKays - VST - Track Rec"
have() { sed -i "s/^ADDIN_VERSION=.*/ADDIN_VERSION=$2/" "$A/$1/addin.manifest"; fake_so "$A/$1/$3" "other-$1"; cp "$A/$1/$3" "$W/$1.so"; }
have live-output-recorder 1.11.0 live-output-recorder.so; have live-library 1.9.0 live-library.so
echo '{ "version": "1.11.0" }' > "$V/plugin.json"; echo '{ "version": "1.10.0" }' > "$L/pkg/track-recorder/JoeKays - VST - Track Rec/plugin.json"; echo mine > "$V/mine"
run; check "newer: install ok" status_ok
check "newer: the recorder stays" cmp -s "$W/live-output-recorder.so" "$A/live-output-recorder/live-output-recorder.so"
check "newer: the same version of the editor is installed" preloads e16layout/live-web-e16.so
check "newer: the plugin stays" test -f "$V/mine"
check "newer: 1.9 is older than 1.10" cmp -s "$L/pkg/live-library/live-library.so" "$A/live-library/live-library.so"
for x in live-output-recorder/live-output-recorder.so live-library/live-library.so; do check "newer: $x registered" preloads "$x"; done
echo '{ "version": "1.9.0" }' > "$V/plugin.json"; run; check "newer: an older plugin is replaced" test ! -e "$V/mine"

echo "-- pages and scripts of older versions"
setup moved; V="$D/nvme/MPC Documents/Devices"; mkdir -p "$V/OXIE16" "$V/OXIE16Web" "$A/webmixer" "$A/oxie16"
echo mine > "$V/OXIE16/track-template.xtd"; echo x > "$V/OXIE16Web/OXIE16Web.lua"; echo x > "$V/OXIE16Web/OXIE16Web.ini"; echo x > "$A/webmixer/gone.js"; echo x > "$A/oxie16/app.js"; run
check "moved: install ok" status_ok
check "moved: the templates stay" grep -qx mine "$V/OXIE16/track-template.xtd"
check "moved: the script of a test version is gone" test ! -e "$V/OXIE16Web"
check "moved: the editor is not where it was" test ! -e "$A/oxie16/app.js" -a -f "$A/oxie16/web.conf"
check "moved: a mixer that was only a page is gone" test ! -e "$A/webmixer"

echo "-- the recorders had other names"
setup names; O="$D/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter"; mkdir -p "$O/VST" "$O/../JoeKays - VST - Live Track Recorder" "$A/oxie16-meter"; echo old > "$O/VST/x.so"
cp "$L/pkg/output-recorder/"* "$A/oxie16-meter/"; mv "$A/oxie16-meter/live-output-recorder.so" "$A/oxie16-meter/meter.so"
sed -i 's/live-output-recorder/oxie16-meter/g; s/oxie16-meter.so/meter.so/' "$A/oxie16-meter/addin.manifest"
( cd "$A/oxie16-meter" && ADDIN_INSTALL_TEST=1 SYSTEMD_ROOT="$D" ADDIN_MOUNTS=/dev/null MOCKBA_ROOTS="$W/none" MOCKBA_PRELOAD_FILE="$W/none/x" PATH="$T/bin:$PATH" sh install.sh -y -n -t "$A/oxie16-meter" >/dev/null 2>&1 )
check "names: the old add-in was loaded" preloads oxie16-meter/meter.so
run; check "names: install ok" status_ok
check "names: the old add-in is gone" sh -c "! ls '$A/oxie16-meter' 2>/dev/null | grep -q . && ! grep -rqs 'oxie16-meter' '$D/etc' '$D/run'"
check "names: the new one is loaded" preloads live-output-recorder/live-output-recorder.so
check "names: one plugin, the new one" test ! -e "$O" -a ! -e "$O/../JoeKays - VST - Live Track Recorder" -a -f "$D/nvme/VST2 Plugins/JoeKays - VST - Track Rec/VST/x.so"

echo "-- update (our trimmed copy, libraries in use)"
setup update; run
exec 9< "$A/live-output-recorder/live-output-recorder.so"; old=$(sha256sum < "$A/live-output-recorder/live-output-recorder.so")
fake_so "$L/pkg/output-recorder/live-output-recorder.so" newer; run
check "update: install ok" status_ok
check "update: the new library is in place" cmp -s "$L/pkg/output-recorder/live-output-recorder.so" "$A/live-output-recorder/live-output-recorder.so"
check "update: a library in use keeps its content (renamed, not rewritten)" test "$old" = "$(sha256sum <&9)"
exec 9<&-

# ---- scripts/uninstaller/launch.sh
uninstall() {
    U="$W/OXIE16Uninstall"; mkdir -p "$U"; tr -d '\r' < scripts/uninstaller/launch.sh > "$U/launch.sh"; addin_files addin-lib.sh "$U"
    : > "$T/systemctl.log"
    ( cd "$U" && PATH="$T/bin:$PATH" OXIE16_TEST_ROOT="$D" AZ0X_SCRIPT_SRCDIR="$U" ADDIN_INSTALL_TEST=1 \
      SYSTEMD_ROOT="$D" ADDIN_MOUNTS=/dev/null MOCKBA_ROOTS="$W/none" MOCKBA_PRELOAD_FILE="$W/none/x" $SH launch.sh )
    grep -q "UNINSTALL OK" "$U/STATUS.txt" || sed 's/^/      | /' "$U/uninstall.log"
}
removed() { grep -q "UNINSTALL OK" "$U/STATUS.txt"; }
nothing_left() {   # no file of ours, and nothing of ours in the list of MPC
    [ -z "$(ls "$A" | grep -v -x -E 'sidekick|other')" ] && ! ls -d "$D"/*/"VST2 Plugins"/JoeKays* "$D"/media/*/"VST2 Plugins"/JoeKays* 2>/dev/null | grep -q . &&
    [ -z "$(find "$D" -name 'OXIE16*.lua' -o -name 'OXIE16*.ini' -o -name 'WebMixer.*')" ] &&
    ! grep -rhs LD_PRELOAD= "$D/etc" "$D/run" | grep -q -E 'oxi|webmixer|e16layout|/live-'
}

echo "-- uninstall: this version"
setup gone; run; V="$D/nvme/MPC Documents/Devices"; uninstall
check "gone: ok" removed
check "gone: nothing is left" nothing_left
check "gone: the empty folder too" test ! -e "$V/OXIE16"
check "gone: Addin Restore stays" test -f "$V/Addin Restore/addin_restore.lua"
check "gone: exactly one MPC restart" restarted_once
uninstall; check "gone: a second time does no harm" removed

echo "-- uninstall: with the Live Web Mixer"
setup gone_mixer; mixer; run; V="$D/nvme/MPC Documents/Devices"
all() { for x in webmixer live-library live-web-server; do sums "$A/$x"; done; sums "$V/WebMixer"; }
before=$(all); uninstall
check "gone_mixer: ok" removed
check "gone_mixer: mixer, library and server are unchanged" test "$before" = "$(all)"
for x in webmixer/live-web-mixer.so live-library/live-library.so live-web-server/live-web-server.so; do check "gone_mixer: $x registered" preloads "$x"; done
check "gone_mixer: all else is gone" test "$(ls "$A" | tr '\n' ' ')" = "live-library live-web-server webmixer "
check "gone_mixer: also from the list" sh -c "! grep -rhs LD_PRELOAD= '$D/etc' '$D/run' | grep -q -E 'oxi|e16layout|live-output'"
check "gone_mixer: script and plugin of the E16 too" test ! -e "$V/OXIE16" -a ! -e "$D/nvme/VST2 Plugins/JoeKays - VST - Track Rec"
check "gone_mixer: it says so" grep -qx "Still installed: Live Web Mixer. The Live Library and the Live Web Server stay for that." "$U/STATUS.txt"
( cd "$A/webmixer" && ADDIN_INSTALL_TEST=1 SYSTEMD_ROOT="$D" ADDIN_MOUNTS=/dev/null MOCKBA_ROOTS="$W/none" MOCKBA_PRELOAD_FILE="$W/none/x" PATH="$T/bin:$PATH" sh uninstall.sh -y -n -t "$A/webmixer" >/dev/null 2>&1 )
uninstall; check "gone_mixer: without the mixer the rest goes too" nothing_left

echo "-- uninstall: others need library or server"
for v in "page web.conf" "script Other.lua"; do
    set -- $v; setup gone_$1; run; mkdir -p "$A/webplugins" "$A/webmixer"; echo page > "$A/webmixer/web.conf"; printf 'ADDIN_NAME="Live Web Plugins"\r\n' > "$A/webplugins/addin.manifest"
    echo 'PATHS = { "/data/mpc-addins/live-library/live-library.so" }' > "$A/webplugins/$2"; uninstall
    check "gone_$1: ok" removed
    check "gone_$1: library and server stay, the old page of the mixer goes" test "$(ls "$A" | tr '\n' ' ')" = "live-library live-web-server webplugins "
    for x in live-library/live-library.so live-web-server/live-web-server.so; do check "gone_$1: $x registered" preloads "$x"; done
    check "gone_$1: it says for whom" grep -q "Still installed: Live Web Plugins\." "$U/STATUS.txt"
    rm -r "$A/webplugins"; uninstall; check "gone_$1: then they go too" nothing_left
done

echo "-- uninstall: up to v1.9.3, with files of the user, somebody else's add-in and a plugin on a drive"
setup gone_old; V="$D/nvme/MPC Documents/Devices"; old_addin oxie16bridge.so mpclib.so ""
F=$(grep -rls LD_PRELOAD= "$D/etc" "$D/run" | head -n 1); sed -i 's#\(LD_PRELOAD=.*\)$#\1:/data/mpc-addins/other/other.so#' "$F"
mkdir -p "$A/webmixer"; echo page > "$A/webmixer/web.conf"; mkdir -p "$A/other" "$A/oxie16-meter" "$V/OXIE16" "$V/Mine" "$D/nvme/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST" "$D/nvme/VST2 Plugins/Other" "$D/media/my stick/VST2 Plugins/JoeKays - VST - OXIE16 Meter/VST"
echo x > "$A/other/other.so"; echo x > "$A/oxie16-meter/meter.so"          # copied by hand, without an uninstaller
echo x > "$V/OXIE16/OXIE16.lua"; echo x > "$V/OXIE16/OXIE16.ini"; echo mine > "$V/OXIE16/mapping.json"; echo x > "$V/Mine/a.lua"; uninstall
check "gone_old: ok" removed
check "gone_old: nothing is left" nothing_left
check "gone_old: the mapping stays, and it says where" sh -c "grep -qx mine '$V/OXIE16/mapping.json' && grep -q 'Devices/OXIE16' '$U/STATUS.txt'"
check "gone_old: what is not ours stays" test -f "$A/other/other.so" -a -f "$V/Mine/a.lua" -a -d "$D/nvme/VST2 Plugins/Other"
check "gone_old: also in the list of MPC" preloads /data/mpc-addins/other/other.so
check "gone_old: exactly one MPC restart" restarted_once

echo "-- uninstall: an add-in whose own uninstaller fails"
setup gone_bad; run; echo 'exit 1' > "$A/live-library/uninstall.sh"; uninstall
check "gone_bad: it is gone all the same" nothing_left

echo "$pass passed, $bad failed"
[ "$bad" = 0 ]
