#!/system/bin/sh
# Bring everything up. Safe to run more than once per boot (temproot re-runs),
# and safe to run from several places at once: only one start proceeds.
MODDIR="${0%/script/*}"; . "$MODDIR/script/common.sh"

[ -f "$MODDIR/disable" ] && exit 0
init_state
detach_from_app start

if ! start_lock; then
    log "start: another start has been running for over a minute, giving up"
    exit 0
fi
trap 'start_unlock' EXIT

# A switcher left running from an older version of the module (it survives
# soft reboots and module updates) is replaced with the installed version.
modver="$(grep -m1 '^version=' "$MODDIR/module.prop" | cut -d= -f2)"
runver="$(cat "$STATE/daemon.ver" 2>/dev/null)"
if daemon_running && [ "$runver" != "$modver" ]; then
    log "switcher running is ${runver:-an old version}, installed is $modver: restarting it"
    oldpid="$(cat "$STATE/daemon.pid" 2>/dev/null)"
    kill "$oldpid" 2>/dev/null; sleep 1; kill -9 "$oldpid" 2>/dev/null
    kill_other_switchers ""
    for p in $(uperf_pids); do kill "$p"; done
    sleep 1
fi

if daemon_running && [ -n "$(uperf_pids)" ]; then
    log "start requested but already running"
    kill_other_switchers "$(cat "$STATE/daemon.pid" 2>/dev/null)"
    guardian_running || nohup sh "$MODDIR/script/guardian.sh" >/dev/null 2>&1 </dev/null &
    exit 0
fi

if stop_file_present; then
    log "STOP file found ($USERDIR or $STATE), not starting (delete it to start again)"
    exit 0
fi

# Boot-loop guard. Each start writes down this boot's id. The switcher clears it
# after running 2 minutes. If a start finds an id from an EARLIER boot still
# there, the phone restarted before that start became stable. Since v2.5 the
# reboot reason is checked too: a restart you asked for (power menu, adb, an
# update) never counts, only crashes, watchdog resets and unknown reasons do.
# Two such restarts in a row turn the module off.
bid="$(cat /proc/sys/kernel/random/boot_id)"
n=0; pend=""; [ -f "$GUARD" ] && read -r n pend <"$GUARD"
case "$n" in ''|*[!0-9]*) n=0 ;; esac
[ -z "$pend" ] && n=0   # old v1.4 format (a bare number) is ignored
if [ -n "$pend" ] && [ "$pend" != "-" ] && [ "$pend" != "$bid" ]; then
    kind="$(boot_reason_kind)"
    if [ "$kind" = "user" ]; then
        log "boot guard: the last restart was requested by you ($(getprop sys.boot.reason)), not counted"
    else
        n=$((n + 1))
        log "boot guard: the phone restarted before the last start was 2 minutes old (reason: ${kind}, $(getprop sys.boot.reason)), count $n"
    fi
fi
if [ "$n" -ge 2 ]; then
    touch "$MODDIR/disable"
    echo "0 -" >"$GUARD"; sync
    log "BOOT GUARD: the phone restarted shortly after the last $n starts. Module turned OFF for safety."
    {
        echo "Ace 6 Perf turned itself off on $(date '+%Y-%m-%d %H:%M')."
        echo "The phone restarted shortly after the module started, $n times in a row."
        echo "Your phone is back to normal: a restart undoes everything this module changes."
        echo "Send ace6perf.log to whoever helps you with the module."
        echo "To try again, turn the module back on in KernelSU. This note goes away by itself."
    } >"$STATE/BOOT_GUARD.txt" 2>/dev/null
    sync_out
    exit 0
fi
echo "$n $bid" >"$GUARD"; sync

log "================ ace6perf start ($modver) ================"
# Settings and games list: keep root-side copies (v2.4); take your /sdcard
# edits if they are newer; fill in defaults if neither exists.
for f in ace6perf.conf games.txt; do
    [ -f "$STATE/$f" ] || sdrun cp -p "$USERDIR/$f" "$STATE/$f" || true
    [ -s "$STATE/$f" ] || cp -f "$MODDIR/config/$f" "$STATE/$f"
done
sync_in
sh "$MODDIR/script/detect.sh"
. "$STATE/detected.env"
. "$MODDIR/script/tweaks.sh"

# Snapshot everything uperf may write, so revert can put it back
for c in top-app foreground background system-background restricted; do
    f=/dev/cpuset/$c/cpus
    [ -f "$f" ] && kbackup "$f" uperf
done
for pol in $POLICIES; do
    for k in scaling_min_freq scaling_max_freq; do
        f=/sys/devices/system/cpu/cpufreq/$pol/$k
        [ -f "$f" ] && kbackup "$f" uperf
    done
done

apply_base

echo "* balance" >"$STATE/perapp_powermode.txt"
echo "balance" >"$STATE/cur_powermode.txt"

if up="$(start_uperf)"; then
    log "uperf running (pid $up)"
else
    log "ERROR: uperf did not start, see uperf_log.txt. Mode switching still runs."
fi

# Mode switcher
if ! daemon_running; then
    kill_stale_daemon
    : >"$STATE/daemon.err"
    nohup sh "$MODDIR/script/daemon.sh" >/dev/null 2>>"$STATE/daemon.err" </dev/null &
    i=0; while [ $i -lt 8 ]; do daemon_running && break; sleep 1; i=$((i + 1)); done
    if daemon_running; then
        log "switcher is running"
    else
        log "ERROR: switcher did not start. Its errors: $(tail -n 5 "$STATE/daemon.err" 2>/dev/null | tr '\n' ' ')"
    fi
fi
# Guardian: restarts the switcher if it ever stops checking in
if ! guardian_running; then
    nohup sh "$MODDIR/script/guardian.sh" >/dev/null 2>&1 </dev/null &
fi
log "start complete"
(sync_out) &

# (The switcher marks this start as stable after 2 minutes.)
