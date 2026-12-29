#!/bin/sh
# remove.sh -- uninstall.sh runs it: removes the folder of the E16 script if it is empty. A mapping in it is yours, it stays.
rmdir "$E16LAYOUT_TEST_ROOT/nvme/MPC Documents/Devices/OXIE16" 2>/dev/null
exit 0
