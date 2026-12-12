#!/system/bin/sh
# Runs on the boot after removal. Kernel is already stock after a reboot,
# so only clean up our files. The games list and settings are kept.
rm -rf /data/adb/ace6perf
rm -f /sdcard/Android/ace6perf/cur_powermode.txt /sdcard/Android/ace6perf/uperf_log.txt*
