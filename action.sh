#!/system/bin/sh
# KernelSU "Action" button: cycle the pinned mode and show status.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/ace6perf
. "$MODDIR/script/common.sh"

cur="$(cfg MODE auto)"
case "$cur" in
    auto) next=performance ;;
    performance) next=balance ;;
    balance) next=powersave ;;
    *) next=auto ;;
esac
if grep -q '^MODE=' "$CONF" 2>/dev/null; then
    sed -i "s/^MODE=.*/MODE=$next/" "$CONF"
else
    echo "MODE=$next" >>"$CONF"
fi

if ! daemon_running || [ -z "$(uperf_pids)" ]; then
    echo "- Services not running (temproot after boot?), starting now..."
    sh "$MODDIR/script/start.sh"
    sleep 3
fi
sleep 3
echo ""
echo "Ace 6 Perf"
echo "  Mode setting : $next   (auto = game/balance/screen-off switching; screen off is always powersave)"
echo "  Active mode  : $(cat /data/adb/ace6perf/cur_mode 2>/dev/null)"
echo "  uperf pid    : $(uperf_pids)"
echo "  Games list   : $USERDIR/games.txt"
echo "  Log          : $LOG"
echo ""
echo "Press again to cycle: auto > performance > balance > powersave > auto"
echo "Revert now: disable the module in KernelSU (takes effect within seconds)."
