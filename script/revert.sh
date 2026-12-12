#!/system/bin/sh
# Undo everything this module changed in the running kernel. A reboot does the same.
MODDIR="${0%/script/*}"; . "$MODDIR/script/common.sh"
init_state
log "================ revert ================"
gp="$(cat "$STATE/guardian.pid" 2>/dev/null)"
guardian_running && kill "$gp" 2>/dev/null
rm -f "$STATE/guardian.pid"
pid="$(cat "$STATE/daemon.pid" 2>/dev/null)"
[ "$pid" != "$PPID" ] && pid_alive "$pid" && kill "$pid" 2>/dev/null
for p in $(switcher_pids); do [ "$p" != "$PPID" ] && kill -9 "$p" 2>/dev/null; done
rm -f "$STATE/daemon.pid"
for p in $(uperf_pids); do kill "$p"; done
# Give uperf a moment to exit before the originals go back, so it cannot write
# over them on its way out
i=0; while [ $i -lt 5 ] && [ -n "$(uperf_pids)" ]; do sleep 1; i=$((i + 1)); done
for p in $(uperf_pids); do kill -9 "$p" 2>/dev/null; done
restore_all
[ -f "$STATE/doze_forced" ] && { SYT=10 sysrun cmd deviceidle unforce >/dev/null; rm -f "$STATE/doze_forced"; }
rm -f "$STATE/fewcores"

# uperf pins thread affinity in app processes (games, launcher, SystemUI,
# system_server, SurfaceFlinger, the ColorOS helpers). Give those threads all
# 8 cores back. Only processes in Android's app groups are touched: kernel
# threads and vendor daemons were never changed by uperf, and ColorOS pins
# some of them on purpose (v2.4 reset every thread on the phone).
TS="taskset"; [ -n "$BB" ] && TS="$BB taskset"
n=0
for p in $(cat /dev/cpuset/top-app/cgroup.procs /dev/cpuset/foreground/cgroup.procs \
              /dev/cpuset/background/cgroup.procs /dev/cpuset/system-background/cgroup.procs \
              /dev/cpuset/restricted/cgroup.procs 2>/dev/null | sort -u); do
    read -r c 2>/dev/null <"/proc/$p/cmdline" || continue   # empty = kernel thread
    [ -n "$c" ] || continue
    if ! $TS -a -p ff "$p" >/dev/null 2>&1; then
        for t in /proc/$p/task/[0-9]*; do $TS -p ff "${t##*/}" >/dev/null 2>&1; done
    fi
    n=$((n + 1))
done
log "  affinity reset on $n app processes"
echo "balance" >"$STATE/cur_powermode.txt" 2>/dev/null
rm -f "$STATE/cur_mode" "$STATE/cur_game"
log "revert complete (thread nice values set by uperf persist until those apps restart or you reboot)"
(sync_out) >/dev/null 2>&1 &
echo "ace6perf: all runtime changes reverted."
