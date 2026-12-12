#!/system/bin/sh
# Guardian: a tiny loop that only checks the switcher's heartbeat file (on
# /data, never /sdcard). If the switcher stops checking in, it runs start.sh,
# which replaces the stuck switcher. It sleeps 60 s between checks.
MODDIR="${0%/script/*}"; . "$MODDIR/script/common.sh"
guardian_running && [ "$(cat "$STATE/guardian.pid" 2>/dev/null)" != "$$" ] && exit 0
detach_from_app guardian
echo $$ >"$STATE/guardian.pid"
trap '' HUP
log "guardian started (pid $$)"
fails=0
while true; do
    sleep 60
    if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
        # The switcher normally reverts on disable. If it is already dead,
        # nothing else would, so do it here (v2.5).
        if daemon_running; then
            log "guardian: module turned off, exiting"
        else
            log "guardian: module turned off and the switcher is not running, reverting"
            sh "$MODDIR/script/revert.sh"
        fi
        exit 0
    fi
    [ "$(cat "$STATE/guardian.pid" 2>/dev/null)" = "$$" ] || exit 0
    daemon_running && continue
    # After deep sleep the clock jumps ahead before the switcher has had a
    # chance to run, so look again a little later before acting.
    sleep 15
    daemon_running && continue
    fails=$((fails + 1))
    if [ "$fails" -gt 20 ]; then
        log "guardian: switcher keeps stopping (20 restarts), giving up until next start"; exit 0
    fi
    log "guardian: switcher stopped checking in, restarting it (restart $fails)"
    sh "$MODDIR/script/start.sh"
done
