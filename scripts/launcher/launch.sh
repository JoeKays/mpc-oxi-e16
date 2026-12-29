#!/bin/sh
# OXI E16 <-> MPC Live III installer launcher (MPC 3.11 "Launchers").
# Started from the mode menu; MPC runs it with /bin/sh (BusyBox ash), cwd and
# AZ0X_SCRIPT_SRCDIR set to this folder. Installs, in one go:
#   1. the signed controller script pair  -> /nvme/MPC Documents/Devices/OXIE16/
#      and the one of the Live Web Mixer      -> /nvme/MPC Documents/Devices/WebMixer/
#   2. the Sidekick panel add-in          -> /data/mpc-addins/sidekick/
#      (only if no Sidekick is installed: an existing one is never overwritten)
#   3. the Live Output Recorder            -> /data/mpc-addins/live-output-recorder/
#   4. the Live Library and the Live Web Server
#                                          -> /data/mpc-addins/live-library/, live-web-server/
#      and the pages of mixer and editor   -> /data/mpc-addins/webmixer/, e16layout/
#   5. the Live Track Recorder VST2 insert       -> /nvme/VST2 Plugins/
#   6. the addin-restore patch            -> /nvme/MPC Documents/Devices/Addin Restore/
#   7. one `systemctl restart acvs` at the very end
# The E16 scene (e16mixer.lua) can NOT be installed from here: the E16 is a
# separate device -- copy script/e16mixer.lua by Disk Mode and reload the
# launcher firmware (see docs/DEPLOY_TOOLCHAIN.md).
# Everything is logged next to this script (install.log). BusyBox ash: POSIX
# sh only, LF line endings.
set -u
SRC="${AZ0X_SCRIPT_SRCDIR:-$(pwd)}"
LOG="$SRC/install.log"
LOCK="$SRC/install.lock"
PKG="$SRC/pkg"
ROOT="${OXIE16_TEST_ROOT:-}"   # tests/test_launcher.sh only; empty on the device
ADDINS="$ROOT/data/mpc-addins"
STEPS=7

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

# one instance at a time (MPC starts a fresh process on every press)
if [ -f "$LOCK" ] && [ -d "/proc/$(cat "$LOCK" 2>/dev/null)" ]; then
    log "refused: an install is already running (pid $(cat "$LOCK"))"
    exit 0
fi
echo $$ > "$LOCK"

log "=== OXI E16 installer started (pid $$, src $SRC) ==="

FAILED=0
ABORT=0
step() { log "STEP: $*"; }
fail() { log "FAIL: $*"; FAILED=1; }
ok() { log "ok: $*"; }
abort() { log "ABORT: $*"; ABORT=1; }

[ -d "$PKG" ] || abort "pkg/ folder missing next to launch.sh"

if [ "$ABORT" = 0 ]; then
    if grep -qi "checksum=PLACEHOLDER" "$PKG/OXIE16.ini" 2>/dev/null; then
        abort "OXIE16.ini is unsigned (checksum=PLACEHOLDER) -- run build_sign.sh before packing"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "1/$STEPS controller script -> /nvme/MPC Documents/Devices/OXIE16/"
    DEVDIR="$ROOT/nvme/MPC Documents/Devices/OXIE16"
    port() { sed -n "s/^$1=//p" "$DEVDIR/OXIE16.ini" 2>/dev/null | tr -d '\r' | head -n 1 | sed 's/[&|\\]/\\&/g'; }
    IN=$(port input); OUT=$(port output)                      # the MIDI port may be another one here
    if mkdir -p "$DEVDIR" && cp "$PKG/OXIE16.lua" "$PKG/OXIE16.ini" "$DEVDIR/"; then
        [ -z "$IN" ] || sed -i "s|^input=.*|input=$IN|" "$DEVDIR/OXIE16.ini"
        [ -z "$OUT" ] || sed -i "s|^output=.*|output=$OUT|" "$DEVDIR/OXIE16.ini"
        sha256sum "$DEVDIR/OXIE16.lua" "$DEVDIR/OXIE16.ini" >> "$LOG" 2>&1
        ok "controller pair copied to $DEVDIR"
    else
        fail "could not copy the controller script to $DEVDIR"
    fi
    MIXDIR="$ROOT/nvme/MPC Documents/Devices/WebMixer"        # it names no port, so the MPC loads it without an E16 too
    if mkdir -p "$MIXDIR" && cp "$PKG/WebMixer.lua" "$PKG/WebMixer.ini" "$MIXDIR/"; then
        ok "script of the Live Web Mixer copied to $MIXDIR"
        for f in "$DEVDIR"/track-template.*; do               # up to v1.9.3 they were there; the old ones stay
            [ ! -f "$f" ] || [ -f "$MIXDIR/${f##*/}" ] || cp "$f" "$MIXDIR/" || log "WARN: could not copy $f"
        done
        T="track-template_[TrackData]"                        # their samples; without them the MPC asks where they are
        if [ -d "$DEVDIR/$T" ]; then
            (cd "$DEVDIR/$T" && find . -type f) | while IFS= read -r f; do
                [ -f "$MIXDIR/$T/$f" ] || { mkdir -p "$(dirname "$MIXDIR/$T/$f")" && cp "$DEVDIR/$T/$f" "$MIXDIR/$T/$f"; } || log "WARN: could not copy $T/$f"
            done
        fi
        # its place in test versions between v1.9.3 and this one; with both, two scripts would do the same work
        OLDWEB="$ROOT/nvme/MPC Documents/Devices/OXIE16Web"
        rm -f "$OLDWEB/OXIE16Web.lua" "$OLDWEB/OXIE16Web.ini"
        [ ! -d "$OLDWEB" ] || rmdir "$OLDWEB" 2>/dev/null || log "WARN: $OLDWEB is not empty, left there"
    else
        fail "could not copy the script of the Live Web Mixer to $MIXDIR"
    fi
fi

# Add-ins are installed straight from pkg/: install.sh stages every file and
# renames it into place. Never cp into the add-in folder first:
# that rewrites a .so the running MPC has mapped.
newer() {   # version version: is the first one newer? Nothing is older than everything
    [ -n "$1" ] && [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)" = "$1" ]
}
version() { sed -n 's/^ADDIN_VERSION="*\([0-9.]*\).*/\1/p' "$1/addin.manifest" 2>/dev/null | head -n 1; }
addin() {   # package-folder add-in-id what
    if [ ! -f "$PKG/$1/install.sh" ]; then fail "pkg/$1/install.sh missing"; return; fi
    HAVE=$(version "$ADDINS/$2")
    if newer "$HAVE" "$(version "$PKG/$1")"; then            # from the catalog: stays, its own installer only registers it again
        if (cd "$ADDINS/$2" && sh install.sh -y -n -t "$ADDINS/$2" >> "$LOG" 2>&1); then ok "$3: the installed version $HAVE is newer and stays"
        else fail "$3 $HAVE: its install.sh failed -- see the log above"; fi
        return
    fi
    if (cd "$PKG/$1" && sh install.sh -y -n -t "$ADDINS/$2" >> "$LOG" 2>&1); then
        ok "$3 installed (restart deferred to the end)"
    else
        fail "$3: install.sh failed -- see the log above"
    fi
}

# A page is files only, no library: a new folder beside the old one, then the swap
page() {   # id what
    NEW="$ADDINS/$1.new"
    rm -rf "$NEW"
    if [ -f "$PKG/$1/web.conf" ] && cp -r "$PKG/$1" "$NEW" && rm -rf "${ADDINS:?}/$1" && mv "$NEW" "$ADDINS/$1"; then
        ok "page of $2 copied to $ADDINS/$1"
    else
        fail "could not copy the page of $2 to $ADDINS/$1"
    fi
}

# The add-in of an older version under another name: out of LD_PRELOAD and its files away
retire() {   # its-folder its-library what
    [ -f "$ADDINS/$1/$2" ] || return 0
    if (cd "$ADDINS/$1" && sh uninstall.sh -y -n -t "$ADDINS/$1" >> "$LOG" 2>&1) && [ ! -f "$ADDINS/$1/$2" ]; then
        ok "$3 of an older version removed"
    else
        log "WARN: $3 of an older version could not be removed"
    fi
}

# Libraries of older versions that are still in LD_PRELOAD although their add-in is gone. Addin Restore up to 1.3.0 lists the first .so of a folder,
# and that was not always the one that its uninstall.sh takes out.
unlist() {   # library...
    (
        set +u; cd "$PKG/live-library" || exit 1
        die() { echo "error: $*"; exit 1; }
        . ./addin-lib.sh
        DIR="$ADDINS/live-library"; SVC=$(mpc_service); resolve_dropin_root "$SVC"; check_lib "$SVC"
        for so in "$@"; do [ -f "$ADDINS/$so" ] || preload_remove "$SVC" "$ADDINS/$so"; done
    ) >> "$LOG" 2>&1 || log "WARN: could not clean the list of libraries"
}

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "2/$STEPS Sidekick panel add-in -> $ADDINS/sidekick/"
    SK="$ADDINS/sidekick"
    if [ -f "$SK/panel.so" ]; then
        # An installed Sidekick is the user's: its files and settings stay as
        # they are. Only its OWN installer runs, to keep it registered in the
        # LD_PRELOAD list next to our add-ins.
        ok "Sidekick is already installed -- left untouched"
        if [ -f "$SK/install.sh" ] && (cd "$SK" && sh install.sh -y -n -t "$SK" >> "$LOG" 2>&1); then
            ok "existing Sidekick registered with its own installer"
        else
            log "WARN: the existing Sidekick could not be registered; if it does not load, run its installer again"
        fi
    else
        addin sidekick sidekick "Sidekick panel add-in"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "3/$STEPS Live Output Recorder -> $ADDINS/live-output-recorder/"
    addin output-recorder live-output-recorder "Live Output Recorder"
    [ "$FAILED" = 1 ] || retire oxie16-meter meter.so "the meter add-in"      # its name up to v1.9.3
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "4/$STEPS library, web server and pages -> $ADDINS/"
    OLD="$ADDINS/oxie16"
    BIND=$(sed -n 's/^[ ]*bind[ ]*=[ ]*\([0-9.]*\).*/\1/p' "$OLD/mpcweb.conf" 2>/dev/null | head -n 1)       # who may open the pages: a choice of the user
    retire oxie16 oxie16bridge.so "the bridge"            # up to v1.9.3
    retire oxie16 mpclib.so "the library"                 # test versions after it: library and server in one add-in
    addin live-library live-library "Live Library"
    CONF="$ADDINS/live-web-server/live-web-server.conf"; HAD=0; [ ! -f "$CONF" ] || HAD=1
    addin live-web-server live-web-server "Live Web Server"
    [ "$FAILED" = 1 ] || [ "$HAD" = 1 ] || sed -i "s/^bind=.*/bind=${BIND:-0.0.0.0}/" "$CONF"       # new installs of the add-in are closed, this setup always had open pages
    if [ "$FAILED" = 0 ]; then                                # the editor was in there up to v1.9.3
        for f in app.js clips.js core.js font.js index.html live.js log.html mixer.js panel.js qlinks.js style.css LICENSE-e16-launcher build.txt mpcweb mpcweb.conf oxie16web; do rm -f "$OLD/$f"; done
    fi
    page oxie16 "the old address of the editor"
    [ -f "$ADDINS/webmixer/live-web-mixer.so" ] || rm -rf "${ADDINS:?}/webmixer"        # they were only pages in older versions
    [ -f "$ADDINS/e16layout/live-web-e16.so" ] || rm -rf "${ADDINS:?}/e16layout"
    addin webmixer webmixer "Live Web Mixer"
    addin e16layout e16layout "Live Web E16"
    addin oxi-e16 oxi-e16 "OXI E16 for MPC"                   # keeps the script of step 1 in its place, updates come from the catalog
    unlist oxie16/oxie16bridge.so oxie16/mpclib.so oxie16-meter/meter.so
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "5/$STEPS Live Track Recorder VST2 insert -> /nvme/VST2 Plugins/"
    VSTPKG="$PKG/track-recorder/JoeKays - VST - Track Rec"
    VSTDST="$ROOT/nvme/VST2 Plugins"
    pver() { sed -n 's/.*"version"[ ]*:[ ]*"\([0-9.]*\)".*/\1/p' "$1/plugin.json" 2>/dev/null | head -n 1; }
    HAVE=$(pver "$VSTDST/JoeKays - VST - Track Rec")
    if newer "$HAVE" "$(pver "$VSTPKG")"; then
        ok "the installed version $HAVE is newer and stays"
    elif [ -d "$VSTPKG" ]; then
        rm -rf "$VSTDST/JoeKays - VST - Track Rec"
        if mkdir -p "$VSTDST" && cp -r "$VSTPKG" "$VSTDST/"; then
            ok "Live Track Recorder copied to $VSTDST/"
            # its names up to v1.9.3 and in test versions; all have the same ID, so only one may be there
            for o in "OXIE16 Meter" "Live Track Recorder"; do
                rm -rf "$VSTDST/JoeKays - VST - $o"
                for d in "$ROOT"/media/*/"VST2 Plugins/JoeKays - VST - $o"; do [ ! -d "$d" ] || log "WARN: please delete the old plugin $d"; done
            done
        else
            fail "could not copy the VST2 plugin to $VSTDST/"
        fi
    else
        fail "pkg/track-recorder/JoeKays - VST - Track Rec/ missing"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "6/$STEPS addin-restore patch -> /nvme/MPC Documents/Devices/Addin Restore/"
    if [ -f "$PKG/addin-restore-patch.sh" ]; then
        ARDIR="$ROOT/nvme/MPC Documents/Devices/Addin Restore"
        if [ -f "$ARDIR/addin_restore.lua" ] && [ -f "$ARDIR/addin_restore.so" ]; then
            ok "addin-restore patch already installed at $ARDIR -- skipped"
        else
            if sh "$PKG/addin-restore-patch.sh" install --confirmed >> "$LOG" 2>&1; then
                ok "addin-restore patch installed (MPC will auto-restore addins after reboots)"
            else
                fail "addin-restore-patch.sh install failed -- see the log tail"
            fi
        fi
    else
        log "WARN: pkg/addin-restore-patch.sh missing -- reboots will require manual reinstall"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "7/$STEPS systemctl restart acvs (unsaved project data is lost!)"
    sync
    if systemctl restart acvs >> "$LOG" 2>&1; then
        ok "acvs restarted; watch journalctl -u acvs -f | grep OXIE16"
    else
        fail "systemctl restart acvs failed"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    log "=== DONE, all steps ok ==="
    echo "INSTALL OK $(date)" > "$SRC/STATUS.txt"
else
    log "=== FINISHED WITH FAILURES (see FAIL lines above) ==="
    echo "INSTALL FAILED $(date) -- see install.log" > "$SRC/STATUS.txt"
fi
rm -f "$LOCK"
