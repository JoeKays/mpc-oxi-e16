#!/bin/sh
# oxie16-mode-daemon.sh -- QEMU stand-in for Sidekick's add-in. Runs INSIDE
# the emulated MPC (the guest), watches the shared panel-cmd file and
# translates each "<seq> qlink mode <n>" line into raw panel notes through
# /run/mpcsurface.fifo. On the real device the add-in does this job (it
# injects into the panel stream inside the MPC app); this daemon proves the
# SAME command format in the emulator before anything touches the device.
#
# The note map (verified on the ACVG instance, 12.12.2026, fifo ch0):
#   0x3b "Project" CYCLES Project 1 -> Project 2 (2nd press), 0x3c Track and
#   0x3f Screen land directly from any state. Every sequence anchors on the
#   non-cycling Track note 0x3c first, so it is deterministic from any mode.
# Mode numbers follow Sidekick's overlay tiles (API-CONTRACT):
#   4 Project 1, 5 Track, 12 Project 2, 15 Screen.
#
# Start:  sh oxie16-mode-daemon.sh &        (then echo commands into panel-cmd)
# Feed:   echo "1 qlink mode 12" > /dev/shm/mpc-sidekick/panel-cmd
# Stop:   kill %1

FIFO=/run/mpcsurface.fifo
CMD=/dev/shm/mpc-sidekick/panel-cmd
last=0
mkdir -p /dev/shm/mpc-sidekick
echo "mode-daemon: watching $CMD, translating into $FIFO"

while :; do
  if [ -f "$CMD" ]; then
    for pair in $(tail -n 40 "$CMD" 2>/dev/null \
                  | awk -v last="$last" '$1+0>last && $2=="qlink" && $3=="mode"{print $1":"$4}'); do
      seq=${pair%%:*}
      mode=${pair##*:}
      case "$mode" in
        4)  echo 'press 0 0x3c 300' >"$FIFO"; sleep 0.3
            echo 'press 0 0x3b 300' >"$FIFO" ;;
        5)  echo 'press 0 0x3c 300' >"$FIFO" ;;
        12) echo 'press 0 0x3c 300' >"$FIFO"; sleep 0.3
            echo 'press 0 0x3b 300' >"$FIFO"; sleep 0.3
            echo 'press 0 0x3b 300' >"$FIFO" ;;
        15) echo 'press 0 0x3f 300' >"$FIFO" ;;
        *)  echo "mode-daemon: unknown mode $mode" ;;
      esac
      last=$seq
      echo "mode-daemon: seq $seq -> mode $mode"
    done
  fi
  sleep 0.25
done
