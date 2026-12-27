#!/bin/sh
# OXI E16 <-> MPC Live III installer launcher (MPC 3.11 "Launchers").
# Started from the mode menu; MPC runs it with /bin/sh (BusyBox ash), cwd and
# AZ0X_SCRIPT_SRCDIR set to this folder. Installs, in one go:
#   1. the signed controller script pair  -> /nvme/MPC Documents/Devices/OXIE16/
#   2. the Sidekick panel add-in          -> /data/mpc-addins/sidekick/
#   3. the OXIE16 Meter add-in            -> /data/mpc-addins/oxie16-meter/
#   4. the oxie16bridge.so (mode sync)    -> /data/mpc-addins/oxie16/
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
    DEVDIR="/nvme/MPC Documents/Devices/OXIE16"
    if mkdir -p "$DEVDIR" && cp "$PKG/OXIE16.lua" "$PKG/OXIE16.ini" "$DEVDIR/"; then
        sha256sum "$DEVDIR/OXIE16.lua" "$DEVDIR/OXIE16.ini" >> "$LOG" 2>&1
        ok "controller pair copied to $DEVDIR"
    else
        fail "could not copy the controller script to $DEVDIR"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "2/$STEPS Sidekick panel add-in -> /data/mpc-addins/sidekick/"
    SK="/data/mpc-addins/sidekick"
    if [ -f "$PKG/sidekick/install.sh" ]; then
        mkdir -p "$SK"
        cp "$PKG/sidekick/"* "$SK/" 2>/dev/null
        if (cd "$SK" && sh install.sh -y -n >> "$LOG" 2>&1); then
            ok "sidekick addin installed (-n: restart deferred to the end)"
        else
            fail "sidekick install.sh failed -- see the log tail"
        fi
    else
        fail "pkg/sidekick/install.sh missing"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "3/$STEPS OXIE16 Meter add-in -> /data/mpc-addins/oxie16-meter/"
    MT="/data/mpc-addins/oxie16-meter"
    if [ -f "$PKG/metering/install.sh" ]; then
        mkdir -p "$MT"
        cp "$PKG/metering/"* "$MT/" 2>/dev/null
        if (cd "$MT" && sh install.sh -y -n >> "$LOG" 2>&1); then
            ok "metering addin installed (-n: restart deferred to the end)"
        else
            fail "metering install.sh failed -- see the log tail"
        fi
    else
        fail "pkg/metering/install.sh missing"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "4/$STEPS OXIE16 Mode Bridge add-in -> /data/mpc-addins/oxie16/"
    BR="/data/mpc-addins/oxie16"
    if [ -f "$PKG/oxie16/install.sh" ]; then
        mkdir -p "$BR"
        cp "$PKG/oxie16/"* "$BR/" 2>/dev/null
        if (cd "$BR" && sh install.sh -y -n >> "$LOG" 2>&1); then
            ok "mode bridge addin installed (LD_PRELOAD updated, restart deferred to the end)"
        else
            fail "oxie16 install.sh failed -- see the log tail"
        fi
    else
        fail "pkg/oxie16/install.sh missing -- mode sync will NOT work (the .so must be registered in LD_PRELOAD)"
    fi
fi

if [ "$ABORT" = 0 ] && [ "$FAILED" = 0 ]; then
    step "5/$STEPS OXIE16 Meter VST2 insert -> /nvme/VST2 Plugins/"
    VSTPKG="$PKG/meter-insert/JoeKays - VST - OXIE16 Meter"
    VSTDST="/nvme/VST2 Plugins"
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
        ARDIR="/nvme/MPC Documents/Devices/Addin Restore"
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
