#!/bin/sh
# OXI E16 <-> MPC Live III installer launcher (MPC 3.11 "Launchers").
# Started from the mode menu; MPC runs it with /bin/sh (BusyBox ash), cwd and
# AZ0X_SCRIPT_SRCDIR set to this folder. Installs, in one go:
#   1. the signed controller script pair  -> /nvme/MPC Documents/Devices/OXIE16/
#      and the same script without a port -> /nvme/MPC Documents/Devices/OXIE16Web/
#   2. the Sidekick panel add-in          -> /data/mpc-addins/sidekick/
#      (only if no Sidekick is installed: an existing one is never overwritten)
#   3. the OXIE16 Meter add-in            -> /data/mpc-addins/oxie16-meter/
#   4. the library mpclib.so, the web server and its page
#                                          -> /data/mpc-addins/oxie16/
#   5. the OXIE16 Meter VST2 insert       -> /nvme/VST2 Plugins/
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
    if mkdir -p "$DEVDIR" && cp "$PKG/OXIE16.lua" "$PKG/OXIE16.ini" "$DEVDIR/"; then
        sha256sum "$DEVDIR/OXIE16.lua" "$DEVDIR/OXIE16.ini" >> "$LOG" 2>&1
        ok "controller pair copied to $DEVDIR"
    else
        fail "could not copy the controller script to $DEVDIR"
    fi
    WEBDIR="$ROOT/nvme/MPC Documents/Devices/OXIE16Web"       # the same script without a port, for the web page without an E16
    if mkdir -p "$WEBDIR" && cp "$PKG/OXIE16Web.lua" "$PKG/OXIE16Web.ini" "$WEBDIR/"; then
        ok "script of the web page copied to $WEBDIR"
    else
        fail "could not copy the script of the web page to $WEBDIR"
    fi
fi

# Add-ins are installed straight from pkg/: install.sh stages every file and
# renames it into place. Never cp into the add-in folder first:
# that rewrites a .so the running MPC has mapped.
addin() {   # package-folder add-in-id what
    if [ ! -f "$PKG/$1/install.sh" ]; then fail "pkg/$1/install.sh missing"; return; fi
    if (cd "$PKG/$1" && sh install.sh -y -n -t "$ADDINS/$2" >> "$LOG" 2>&1); then
        ok "$3 installed (restart deferred to the end)"
    else
        fail "$3: install.sh failed -- see the log above"
    fi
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
    step "3/$STEPS OXIE16 Meter add-in -> $ADDINS/oxie16-meter/"
    addin metering oxie16-meter "OXIE16 Meter add-in"
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "4/$STEPS OXIE16 web page and library -> $ADDINS/oxie16/"
    OLD="$ADDINS/oxie16"
    if [ -f "$OLD/oxie16bridge.so" ]; then          # up to v1.9.3: takes its library out of LD_PRELOAD and its files away
        if (cd "$OLD" && sh uninstall.sh -y -n -t "$OLD" >> "$LOG" 2>&1) && [ ! -f "$OLD/oxie16bridge.so" ]; then
            ok "the bridge of an older version removed"
        else
            log "WARN: the bridge of an older version could not be removed, it does no harm"
        fi
    fi
    addin oxie16 oxie16 "OXIE16 web page and library"
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "5/$STEPS OXIE16 Meter VST2 insert -> /nvme/VST2 Plugins/"
    VSTPKG="$PKG/meter-insert/JoeKays - VST - OXIE16 Meter"
    VSTDST="$ROOT/nvme/VST2 Plugins"
    if [ -d "$VSTPKG" ]; then
        rm -rf "$VSTDST/JoeKays - VST - OXIE16 Meter"
        if mkdir -p "$VSTDST" && cp -r "$VSTPKG" "$VSTDST/"; then
            ok "OXIE16 Meter VST2 plugin copied to $VSTDST/"
        else
            fail "could not copy the VST2 plugin to $VSTDST/"
        fi
    else
        fail "pkg/meter-insert/JoeKays - VST - OXIE16 Meter/ missing"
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
