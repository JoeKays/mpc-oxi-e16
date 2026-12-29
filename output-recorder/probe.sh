#!/bin/sh
# Live Output Recorder probe (M0') - run on the MPC OS shell (QEMU console or SSH).
# Read-only, changes nothing. Paste the output into the project chat.
echo "=== Live Output Recorder probe (M0') ==="
PID=$(pidof MPC 2>/dev/null || pidof acvs 2>/dev/null || pidof mpc 2>/dev/null)
echo "app pid: $PID"
echo "--- 1. does the app hold a PCM device? (KEY probe) ---"
ls -l /proc/$PID/fd 2>/dev/null | grep snd
echo "--- 2. libasound loaded? ---"
grep -i asound /proc/$PID/maps 2>/dev/null | head -n 3
echo "--- 3. dynamic deps of the binary ---"
ldd /usr/bin/MPC 2>/dev/null | grep -iE 'asound|audio' || echo "ldd: no asound entry (or ldd failed)"
readelf -d /usr/bin/MPC 2>/dev/null | grep NEEDED || echo "readelf not available"
echo "--- 4. tinyALSA traces ---"
strings /usr/bin/MPC 2>/dev/null | grep -ci tinyalsa
echo "--- 5. ALSA card + PCM state ---"
cat /proc/asound/cards 2>/dev/null
ls -l /dev/snd/ 2>/dev/null
cat /proc/asound/card*/pcm*p/sub*/hw_params 2>/dev/null
echo "--- 6. hw meter elements? ---"
amixer controls 2>/dev/null | grep -iE 'peak|meter|vu|level' || echo "no meter-like mixer elements"
echo "--- 7. existing addins ---"
ls /data/mpc-addins/ 2>/dev/null
echo "=== end probe ==="
