#!/bin/sh
# OXI E16 for MPC: removes everything OXIE16Setup or the Open MPC catalog installed, any version (MPC 3.11 "Launchers").
# Started from the mode menu like the setup; MPC runs it with /bin/sh (BusyBox ash). Works from a shell too: sh launch.sh
#   1. the add-ins                -> /data/mpc-addins/, with the names of all versions, also out of LD_PRELOAD
#   2. the controller script      -> MPC Documents/Devices/OXIE16/
#   3. the recorder plugin        -> VST2 Plugins/, all its names, also on USB drives and SD cards that are plugged in
#   4. one `systemctl restart acvs` at the very end
# The Live Web Mixer and the Live Web Plugins are projects of their own: they stay, and with them, or any other add-in that needs them, the Live Library
# and the Live Web Server.
# Stays: mapping, Q-Link layouts, track templates and recordings (yours), MPC Sidekick, Addin Restore and all other add-ins.
# e16mixer.lua on the E16 cannot be removed from here.
# Everything is logged next to this script (uninstall.log). POSIX sh only, LF line endings.
set -u
SRC="${AZ0X_SCRIPT_SRCDIR:-$(cd "$(dirname "$0")" && pwd)}"
LOG="$SRC/uninstall.log"
LOCK="$SRC/uninstall.lock"
ROOT="${OXIE16_TEST_ROOT:-}"   # tests/test_launcher.sh only; empty on the device
ADDINS="$ROOT/data/mpc-addins"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }
FAILED=0
fail() { log "FAIL: $*"; FAILED=1; }

# one instance at a time (MPC starts a fresh process on every press)
if [ -f "$LOCK" ] && [ -d "/proc/$(cat "$LOCK" 2>/dev/null)" ]; then
    log "refused: it is already running (pid $(cat "$LOCK"))"
    exit 0
fi
echo $$ > "$LOCK"
log "=== OXI E16 uninstaller started (pid $$, src $SRC) ==="
KEPT=""

# ---- 1. add-ins. Each has its own uninstall.sh; one that was copied by hand has none, or it can fail: the folder goes either way,
# and the list of libraries is cleaned below. The one that puts the script back at the start of MPC comes first.
IDS="oxi-e16 e16layout live-output-recorder oxie16 oxie16-meter"; MIXER=1
[ -f "$ADDINS/webmixer/live-web-mixer.so" ] || { MIXER=0; IDS="$IDS webmixer"; }      # without the library it is only an old page
# Who else needs the Live Library or the Live Web Server? An add-in with a page for the server, or with a script that loads the library
USERS=""
for d in "$ADDINS"/*/; do
    id=$(basename "$d")
    case " $IDS live-library live-web-server " in *" $id "*) continue ;; esac
    if [ -f "$d/web.conf" ] || grep -qs 'mpc-addins/live-library/' "$d"*.lua; then
        name=$(sed -n 's/^ADDIN_NAME="*\([^"]*\).*/\1/p' "$d/addin.manifest" 2>/dev/null | tr -d '\r' | head -n 1)
        USERS="$USERS${USERS:+, }${name:-$id}"
    fi
done
[ -n "$USERS" ] || IDS="$IDS live-web-server live-library"
[ -z "$USERS" ] || log "note: the Live Library and the Live Web Server stay, because others need them: $USERS"
for id in $IDS; do
    d="$ADDINS/$id"
    [ -d "$d" ] || continue
    if [ -f "$d/uninstall.sh" ]; then
        (cd "$d" && sh uninstall.sh -y -n -t "$d" >> "$LOG" 2>&1) || log "note: uninstall.sh of $id did not finish, its folder is removed anyway"
    fi
    rm -rf "${ADDINS:?}/${id:?}"
    if [ -e "$d" ]; then fail "could not remove $d"; else log "ok: add-in $id removed"; fi
done

# Libraries that are still in the list of MPC although they are gone. Other add-ins in it stay.
(
    set +u; cd "$SRC" || exit 1
    die() { echo "error: $*"; exit 1; }
    . ./addin-lib.sh
    DIR="$ADDINS/live-library"; SVC=$(mpc_service); resolve_dropin_root "$SVC"; check_lib "$SVC"
    GONE="oxi-e16/oxi-e16.so e16layout/live-web-e16.so live-output-recorder/live-output-recorder.so oxie16/oxie16bridge.so oxie16/mpclib.so oxie16-meter/meter.so"
    [ $MIXER = 1 ] || GONE="$GONE webmixer/live-web-mixer.so"
    [ -n "$USERS" ] || GONE="$GONE live-web-server/live-web-server.so live-library/live-library.so"
    for so in $GONE; do
        preload_remove "$SVC" "$ADDINS/$so"
    done
    svc daemon-reload
) >> "$LOG" 2>&1 || log "note: the list of libraries could not be cleaned. It is made new when the MPC is switched off and on"

# ---- 2. controller scripts
script() {   # folder name-of-the-script...
    d="$1"; shift
    [ -d "$d" ] || return 0
    for n in "$@"; do rm -f "$d/$n.lua" "$d/$n.ini" "$d/$n.lua.new" "$d/$n.ini.new" "$d/$n.ini.mix"; done
    for n in "$@"; do [ ! -e "$d/$n.lua" ] || fail "could not remove $d/$n.lua"; done
    if rmdir "$d" 2>/dev/null; then log "ok: $d removed"
    else log "ok: script removed, your own files stay in $d"; KEPT="$KEPT
  ${d#"$ROOT"}"; fi
}
for r in /nvme /storage /data/UserData /sdcard; do
    dev="$ROOT$r/MPC Documents/Devices"
    script "$dev/OXIE16" OXIE16
    [ $MIXER = 1 ] || script "$dev/WebMixer" WebMixer
    script "$dev/OXIE16Web" OXIE16Web        # test versions between v1.9.3 and v2.0.0
done

# ---- 3. the plugin
for v in "$ROOT/nvme/VST2 Plugins" "$ROOT/storage/VST2 Plugins" "$ROOT/data/UserData/VST2 Plugins" "$ROOT/sdcard/VST2 Plugins" "$ROOT"/media/*/"VST2 Plugins"; do
    for n in "Track Rec" "Live Track Recorder" "OXIE16 Meter"; do
        p="$v/JoeKays - VST - $n"
        [ -d "$p" ] || continue
        rm -rf "$p"
        if [ -e "$p" ]; then fail "could not remove $p"; else log "ok: $p removed"; fi
    done
done

[ ! -d "$ADDINS/sidekick" ] || log "note: MPC Sidekick stays. Remove it with: sh /data/mpc-addins/sidekick/uninstall.sh"
sync

# The result is written before the restart: this script is a child of MPC and may end with it.
if [ "$FAILED" = 0 ]; then log "=== DONE, restarting MPC ==="; echo "UNINSTALL OK $(date)" > "$SRC/STATUS.txt"
else log "=== FINISHED WITH FAILURES (see FAIL lines above), restarting MPC ==="; echo "UNINSTALL FAILED $(date) -- see uninstall.log" > "$SRC/STATUS.txt"; fi
[ -z "$USERS" ] || echo "Still installed: $USERS. The Live Library and the Live Web Server stay for that." >> "$SRC/STATUS.txt"
[ -z "$KEPT" ] || echo "Your own files are still in:$KEPT" >> "$SRC/STATUS.txt"
rm -f "$LOCK"
sync
systemctl restart acvs >> "$LOG" 2>&1 || log "FAIL: MPC could not be restarted, switch it off and on"
