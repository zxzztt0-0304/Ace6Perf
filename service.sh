#!/system/bin/sh
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/ace6perf
. "$MODDIR/script/common.sh"
# Do not block boot; wait for the user to unlock so /sdcard is readable
(
    wait_until_unlocked
    sleep 30   # let ColorOS finish its own boot-time tuning first
    sh "$MODDIR/script/start.sh"
) &
