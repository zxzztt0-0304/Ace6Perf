#!/system/bin/sh
# ace6perf shared helpers. Everything here writes to sysfs/procfs only (RAM),
# so a reboot always returns the phone to stock.

MODDIR="${MODDIR:-/data/adb/modules/ace6perf}"
STATE=/data/adb/ace6perf             # root-only: backups, generated config, pids
# Shared storage (/sdcard) is a FUSE mount served by an app (MediaProvider).
# When ColorOS freezes or slows that app, any file access there can hang for
# hours. Since v2.4 the module works only from $STATE and keeps a copy of its
# files in $USERDIR for you to read and edit, using short time-limited copies.
USERDIR=/sdcard/Android/ace6perf     # your copy: games list, settings, logs
LOG="$STATE/ace6perf.log"
CONF="$STATE/ace6perf.conf"
GAMESF="$STATE/games.txt"
BACKUP="$STATE/backup.tsv"
GRP="$STATE/groups"
LOCK="$STATE/start.lock"             # one start at a time (v2.5)

# Prefer KernelSU's busybox, fall back to toybox
for bb in /data/adb/ksu/bin/busybox /data/adb/magisk/busybox; do
    [ -x "$bb" ] && { BB="$bb"; break; }
done

log() {
    [ -d "$STATE" ] || mkdir -p "$STATE" 2>/dev/null
    if [ -f "$LOG" ] && [ "$(wc -c <"$LOG" 2>/dev/null)" -gt 262144 ]; then
        mv -f "$LOG" "$LOG.old"
    fi
    echo "$(date '+%m-%d %H:%M:%S') $*" >>"$LOG" 2>/dev/null
}

# Run a command that touches /sdcard, killed after 5 s if storage hangs
sdrun() { timeout -s 9 "${SDT:-5}" "$@" </dev/null 2>/dev/null; }
# Run a system command (dumpsys, cmd) with a time limit, so a slow binder
# call can never stall the switcher
sysrun() { timeout -s 9 "${SYT:-8}" "$@" </dev/null 2>/dev/null; }

# Bring in edits you made to the /sdcard copy of the settings or games list
sync_in() {
    local f sm lm
    for f in ace6perf.conf games.txt; do
        sdrun cp -p "$USERDIR/$f" "$STATE/$f.in" || { rm -f "$STATE/$f.in"; continue; }
        if [ -s "$STATE/$f.in" ] && ! cmp -s "$STATE/$f.in" "$STATE/$f"; then
            sm="$(stat -c %Y "$STATE/$f.in" 2>/dev/null)"; lm="$(stat -c %Y "$STATE/$f" 2>/dev/null)"
            if [ ! -f "$STATE/$f" ] || [ "${sm:-0}" -gt "${lm:-0}" ]; then
                mv -f "$STATE/$f.in" "$STATE/$f"; log "sync: took your edited $f from $USERDIR"
            fi
        fi
        rm -f "$STATE/$f.in"
    done
}

# Refresh the /sdcard copies (logs, recorder, settings, games list)
sync_out() {
    sdrun mkdir -p "$USERDIR" || return 1
    local f
    for f in ace6perf.conf games.txt; do
        [ -f "$STATE/$f" ] || continue
        sdrun cmp -s "$STATE/$f" "$USERDIR/$f" || sdrun cp -p "$STATE/$f" "$USERDIR/$f"
    done
    for f in ace6perf.log ace6perf.log.old game_trace.csv game_trace.csv.old uperf_log.txt detect_check.txt BOOT_GUARD.txt; do
        [ -f "$STATE/$f" ] && sdrun cp "$STATE/$f" "$USERDIR/$f"
    done
    [ -f "$STATE/BOOT_GUARD.txt" ] || sdrun rm -f "$USERDIR/BOOT_GUARD.txt"
    return 0
}

# Read KEY from the settings file without sourcing it (parsed as data, never
# executed, because you can edit the copy on shared storage).
cfg() {
    local v
    v="$(grep -m1 "^$1=" "$CONF" 2>/dev/null | cut -d= -f2- | tr -cd 'A-Za-z0-9_.-')"
    [ -n "$v" ] && echo "$v" || echo "$2"
}
cfg_num() {
    local v; v="$(cfg "$1" "$2")"
    case "$v" in ''|*[!0-9]*) echo "$2" ;; *) echo "$v" ;; esac
}

init_state() {
    mkdir -p "$STATE" "$GRP"
    chmod 0700 "$STATE"
    local bid; bid="$(cat /proc/sys/kernel/random/boot_id)"
    if [ "$(cat "$STATE/boot_id" 2>/dev/null)" != "$bid" ]; then
        # New boot: the kernel is back to stock, old backups are meaningless
        rm -rf "$BACKUP" "${GRP:?}"/* "$STATE"/*.pid "$LOCK" "$STATE/doze_forced" "$STATE/fewcores"
        echo "$bid" >"$STATE/boot_id"
    fi
    touch "$BACKUP"
}

# ---- start lock (v2.5) ------------------------------------------------------
# The WebUI, the Action button, the guardian and the boot start can all call
# start.sh within the same second. Only one may run at a time, or each would
# spawn its own switcher. mkdir is atomic, so it is the lock.
start_lock() {
    local i=0 lp age
    while ! mkdir "$LOCK" 2>/dev/null; do
        lp="$(cat "$LOCK/pid" 2>/dev/null)"
        age=$(( $(date +%s) - $(stat -c %Y "$LOCK" 2>/dev/null || echo 0) ))
        if ! pid_alive "$lp" || [ "$age" -gt 180 ]; then
            rm -rf "$LOCK"; continue      # left behind by a start that died
        fi
        i=$((i + 1))
        [ "$i" -ge 90 ] && return 1
        sleep 1
    done
    echo $$ >"$LOCK/pid"
    return 0
}
start_unlock() { [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ] && rm -rf "$LOCK"; }

_in_backup() { awk -F'\t' -v p="$1" '$1==p{f=1;exit} END{exit !f}' "$BACKUP"; }
_backup_val() { awk -F'\t' -v p="$1" '$1==p{sub(/^[^\t]*\t/,"");print;exit}' "$BACKUP"; }

# kset <path> <value> [group]
# Saves the original value once per boot, remembers which group touched the
# path, then writes. Missing paths are skipped (logged once at detect time).
kset() {
    local p="$1" v="$2" g="${3:-base}"
    [ -f "$p" ] || return 1
    _in_backup "$p" || printf '%s\t%s\n' "$p" "$(head -n1 "$p" 2>/dev/null)" >>"$BACKUP"
    grep -qxF "$p" "$GRP/$g" 2>/dev/null || echo "$p" >>"$GRP/$g"
    [ "$(head -n1 "$p" 2>/dev/null)" = "$v" ] && return 0
    if echo "$v" >"$p" 2>/dev/null; then
        [ -n "$KQUIET" ] || log "  set $p = $v"
    else
        [ -n "$KQUIET" ] || log "  FAIL $p = $v (kernel refused; left as is)"
        return 1
    fi
}

# Remember a path's current value for revert, without writing anything
kbackup() {
    local p="$1" g="${2:-base}"
    [ -f "$p" ] || return 1
    _in_backup "$p" || printf '%s\t%s\n' "$p" "$(head -n1 "$p" 2>/dev/null)" >>"$BACKUP"
    grep -qxF "$p" "$GRP/$g" 2>/dev/null || echo "$p" >>"$GRP/$g"
}

# Put back the original values of every path a group touched
restore_group() {
    local g="$1" p v
    [ -f "$GRP/$g" ] || return 0
    while read -r p; do
        [ -n "$p" ] || continue
        v="$(_backup_val "$p")"
        echo "$v" >"$p" 2>/dev/null && { [ -n "$KQUIET" ] || log "  restore $p = $v"; }
    done <"$GRP/$g"
    rm -f "$GRP/$g"
}

restore_all() {
    local p v
    [ -s "$BACKUP" ] || return 0
    tac "$BACKUP" 2>/dev/null >"$STATE/backup.rev" || cp "$BACKUP" "$STATE/backup.rev"
    while IFS="$(printf '\t')" read -r p v; do
        [ -n "$p" ] && echo "$v" >"$p" 2>/dev/null && log "  restore $p = $v"
    done <"$STATE/backup.rev"
    rm -f "$BACKUP" "$STATE/backup.rev" "${GRP:?}"/*
}

# Processes started from the KernelSU app (WebUI, Action button, temproot) live
# in that app's process group. When ColorOS freezes or kills the app, Android
# kills its whole group, and our services with it. Move this shell (and every
# child it starts afterwards) out of the app's groups, into low-priority system
# groups.
detach_from_app() {
    local f moved=""
    for f in /sys/fs/cgroup/cgroup.procs /acct/cgroup.procs /dev/cpuset/system-background/cgroup.procs /dev/cpuctl/background/cgroup.procs; do
        [ -f "$f" ] || continue
        if { echo $$ >"$f"; } 2>/dev/null; then moved="$moved ok:$f"; else moved="$moved FAIL:$f"; fi
    done
    log "  detach ($1 pid $$):$moved | now in: $(tr '\n' ' ' <"/proc/$$/cgroup" 2>/dev/null | cut -c1-200)"
}

# Boot-loop guard state: "<crash count> <boot id of a start not yet confirmed stable>"
GUARD="$STATE/bootguard"
guard_mark_stable() { echo "0 -" >"$GUARD" 2>/dev/null; rm -f "$STATE/BOOT_GUARD.txt"; sync; }

pid_alive() { [ -n "$1" ] && [ -d "/proc/$1" ]; }

# Running = the switcher's pid is alive AND it checked in during the last 30 s.
# A frozen switcher (alive but stuck) counts as not running, so it gets replaced.
daemon_running() {
    local pid hb now
    pid="$(cat "$STATE/daemon.pid" 2>/dev/null)"
    pid_alive "$pid" && grep -q "daemon.sh" "/proc/$pid/cmdline" 2>/dev/null || return 1
    hb="$(stat -c %Y "$STATE/heartbeat" 2>/dev/null)"; now="$(date +%s)"
    [ -n "$hb" ] && [ $((now - hb)) -le 30 ]
}

# Every switcher process on the system (v2.5). Looks at real shells only and
# skips the short-lived subshells a switcher forks (their parent is a switcher
# too), so only the main loops are listed. Costs one fork per shell process,
# so it is used at start-up, never in the 2 s loop.
switcher_pids() {
    local d p c pp
    for d in /proc/[0-9]*; do
        p="${d#/proc/}"
        read -r c 2>/dev/null <"$d/comm" || continue
        case "$c" in sh|mksh|ash|busybox|dash) ;; *) continue ;; esac
        case "$({ tr '\0' ' ' <"$d/cmdline"; } 2>/dev/null)" in *script/daemon.sh*) ;; *) continue ;; esac
        pp="$(awk '/^PPid:/{print $2}' "$d/status" 2>/dev/null)"
        case "$({ tr '\0' ' ' <"/proc/$pp/cmdline"; } 2>/dev/null)" in *script/daemon.sh*) continue ;; esac
        echo "$p"
    done
}

# Kill every switcher except <keep> (empty = all). Catches switchers whose pid
# was overwritten in daemon.pid by a second start, which v2.4 could never stop.
kill_other_switchers() {
    local p
    for p in $(switcher_pids); do
        [ -n "$1" ] && [ "$p" = "$1" ] && continue
        log "switcher pid $p is not the one on record, stopping it"
        kill -9 "$p" 2>/dev/null
    done
}

# Kill a switcher that is alive but stuck (e.g. frozen together with the app),
# and any switcher that is not the one on record
kill_stale_daemon() {
    local pid
    pid="$(cat "$STATE/daemon.pid" 2>/dev/null)"
    if pid_alive "$pid" && grep -q "daemon.sh" "/proc/$pid/cmdline" 2>/dev/null; then
        log "switcher pid $pid is stuck (no check-in for 30 s, state $(grep -m1 State /proc/$pid/status 2>/dev/null | tr -s ' \t' ' ')), replacing it"
        kill -9 "$pid" 2>/dev/null
    fi
    kill_other_switchers ""
    sleep 1
}

uperf_pids() { pidof uperf 2>/dev/null; }

# (Re)start uperf from the generated config and keep it off the game's cores.
# Prints the new pid(s); returns 1 if it did not come up. Used by start.sh and
# by the switcher's watchdog, so both do exactly the same thing.
start_uperf() {
    local p t up
    for p in $(uperf_pids); do kill "$p" 2>/dev/null; done
    sleep 1
    sed -e "s#@USERDIR@#$STATE#g" -e "s#@STATEDIR@#$STATE#g" "$MODDIR/config/ace6.json" >"$STATE/uperf.json"
    [ -f "$STATE/uperf_log.txt" ] && mv -f "$STATE/uperf_log.txt" "$STATE/uperf_log.txt.bak"
    "$MODDIR/bin/uperf" "$STATE/uperf.json" -o "$STATE/uperf_log.txt"
    sleep 2
    up="$(uperf_pids)"
    [ -n "$up" ] || return 1
    # uperf itself must never compete with the foreground app
    for p in $up; do
        for t in /proc/$p/task/*; do echo "${t##*/}" >/dev/cpuset/background/tasks 2>/dev/null; done
    done
    echo "$up"
}

guardian_running() {
    local pid; pid="$(cat "$STATE/guardian.pid" 2>/dev/null)"
    pid_alive "$pid" && grep -q "guardian.sh" "/proc/$pid/cmdline" 2>/dev/null
}

# Manual off switch: a file named STOP in the /sdcard folder (any file manager)
# or in the root-only state folder (works even when /sdcard hangs)
stop_file_present() {
    [ -f "$STATE/STOP" ] && return 0
    SDT="${SDT:-5}" sdrun ls "$USERDIR/STOP" >/dev/null
}

# Sound is playing or being recorded: music, a call, voice chat. First a free
# check of the kernel's PCM streams, then (offloaded music and calls do not
# always show there) one time-limited look at the audio service.
media_active() {
    grep -qs 'state: RUNNING' /proc/asound/card*/pcm*/sub*/status 2>/dev/null && return 0
    sysrun dumpsys audio | grep -qE 'state:started|mMode=MODE_IN_C|Actual mode = MODE_IN_C'
}

# Bytes moved on all network interfaces except loopback
net_bytes() {
    awk 'NR>2 { sub(/^ +/, ""); n=split($0, a, /[: ]+/); if (n>=10 && a[1]!="lo") s+=a[2]+a[10] } END { printf "%.0f", s }' /proc/net/dev 2>/dev/null
}

# Why the phone rebooted last time, grouped: "crash", "user" or "unknown".
# Used by the boot-loop guard so that your own restarts never count.
boot_reason_kind() {
    local r; r="$(getprop sys.boot.reason 2>/dev/null)"
    case "$r" in
        '') echo unknown ;;
        *panic*|*watchdog*|*hw_reset*|*hard_reset*|*crash*|*oops*|*thermal*|*ocp*|*uvlo*|*s3_wakeup*) echo crash ;;
        reboot,*|shutdown*|cold*|warm*|hard,*) echo user ;;
        *) echo unknown ;;
    esac
}

wait_until_unlocked() {
    while [ "$(getprop sys.boot_completed)" != "1" ]; do sleep 2; done
    # Shared storage is ready once the user has unlocked. Give up waiting after
    # about 10 minutes: since v2.4 the module does not need it to run.
    local t=/sdcard/Android/.ace6perf_test i=0
    until sdrun touch "$t"; do
        i=$((i + 1)); [ "$i" -ge 120 ] && break
        sleep 3
    done
    sdrun rm -f "$t"
}
