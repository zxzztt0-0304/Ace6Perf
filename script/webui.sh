#!/system/bin/sh
# Backend for the Clynkx WebUI. The WebUI only ever runs this script, and
# every argument is checked here before it touches a file.
MODDIR="${0%/script/*}"; . "$MODDIR/script/common.sh"
GAMES="$GAMESF"
mirror() { ( sync_in; sync_out ) >/dev/null 2>&1 & }

is_pkg()  { case "$1" in ''|.*|*[!A-Za-z0-9._]*) return 1 ;; esac; }
is_mode() { case "$1" in performance|fast|balance) return 0 ;; esac; return 1; }
is_num()  { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }

# Every setting the WebUI may read or change, with its allowed range
CONF_KEYS="GPU_GAME_FLOOR_PCT DDR_GAME_FLOOR_PCT TOPAPP_UCLAMP_MIN_GAME BG_UCLAMP_MAX_GAME \
BG_UCLAMP_MAX_DAILY BG_UCLAMP_MAX_SAVE READAHEAD_GAME READAHEAD_DAILY TOUCH_GAME_MODE \
TAME_KERNEL_BOOST POLL_SECONDS SCREENOFF_FEW_CORES DEEP_SLEEP_MIN GAME_HEAT_PLUS \
MEDIA_KEEPS_AWAKE NET_BUSY_KBPS"
conf_range() {
    case "$1" in
        GPU_GAME_FLOOR_PCT) echo "0 80" ;;
        DDR_GAME_FLOOR_PCT) echo "0 100" ;;
        TOPAPP_UCLAMP_MIN_GAME|BG_UCLAMP_MAX_GAME|BG_UCLAMP_MAX_DAILY|BG_UCLAMP_MAX_SAVE) echo "0 100" ;;
        READAHEAD_GAME|READAHEAD_DAILY) echo "64 4096" ;;
        TOUCH_GAME_MODE|TAME_KERNEL_BOOST|SCREENOFF_FEW_CORES|MEDIA_KEEPS_AWAKE) echo "0 1" ;;
        DEEP_SLEEP_MIN) echo "0 120" ;;
        GAME_HEAT_PLUS) echo "0 5" ;;
        POLL_SECONDS) echo "1 10" ;;
        NET_BUSY_KBPS) echo "1 10000" ;;
        *) return 1 ;;
    esac
}

set_conf() {  # KEY VALUE (already validated)
    mkdir -p "$STATE"
    if grep -q "^$1=" "$CONF" 2>/dev/null; then
        sed -i "s/^$1=.*/$1=$2/" "$CONF"
    else
        echo "$1=$2" >>"$CONF"
    fi
}

# Replace the games list in one step (rename), so the switcher never reads a
# half-written file
put_games() { cat >"$GAMES.tmp" && mv -f "$GAMES.tmp" "$GAMES"; }

rd() { head -n1 "$1" 2>/dev/null; }

case "$1" in
status)
    echo "version=$(grep -m1 '^version=' "$MODDIR/module.prop" | cut -d= -f2)"
    echo "setting=$(cfg MODE auto)"
    echo "active=$(rd "$STATE/cur_mode")"
    echo "game=$(rd "$STATE/cur_game")"
    echo "uperf=$(uperf_pids)"
    echo "swver=$(rd "$STATE/daemon.ver")"
    daemon_running && echo "daemon=1" || echo "daemon=0"
    [ -f "$MODDIR/disable" ] && echo "disabled=1" || echo "disabled=0"
    [ -f "$STATE/BOOT_GUARD.txt" ] && echo "guard=1" || echo "guard=0"
    SDT=2 stop_file_present && echo "stopfile=1" || echo "stopfile=0"
    guardian_running && echo "guardian=1" || echo "guardian=0"
    for c in 0 1 2 3 4 5 6 7; do
        printf 'cpu%s=%s\n' "$c" "$(rd /sys/devices/system/cpu/cpu$c/cpufreq/scaling_cur_freq)"
    done
    echo "max0=$(rd /sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq)"
    echo "max6=$(rd /sys/devices/system/cpu/cpufreq/policy6/cpuinfo_max_freq)"
    echo "gpu=$(rd /sys/class/kgsl/kgsl-3d0/devfreq/cur_freq)"
    echo "gpumax=$(rd /sys/class/kgsl/kgsl-3d0/devfreq/max_freq)"
    echo "temp=$(rd /sys/class/power_supply/battery/temp)"
    echo "batt=$(rd /sys/class/power_supply/battery/capacity)"
    echo "bstat=$(rd /sys/class/power_supply/battery/status)"
    echo "bcur=$(rd /sys/class/power_supply/battery/current_now)"
    echo "bvolt=$(rd /sys/class/power_supply/battery/voltage_now)"
    echo "sleeprep=$(rd "$STATE/sleep_report")"
    [ -f "$STATE/doze_forced" ] && echo "doze=1" || echo "doze=0"
    [ -s "$STATE/groups/heat" ] && echo "heat=1" || echo "heat=0"
    [ -d /data/adb/modules/ExtremeGT ] && [ ! -f /data/adb/modules/ExtremeGT/disable ] && [ ! -f /data/adb/modules/ExtremeGT/remove ] && echo "egt=1" || echo "egt=0"
    echo "model=$(getprop ro.product.model)"
    # per-core busy and total jiffies, for the real-load figure
    awk '/^cpu[0-7] /{b=$2+$3+$4+$7+$8; printf "stat%s=%d %d\n", substr($1,4), b, b+$5+$6}' /proc/stat
    ;;
setmode)
    case "$2" in auto|performance|balance|powersave|fast) ;; *) echo "bad mode" >&2; exit 2 ;; esac
    set_conf MODE "$2"
    log "webui: MODE=$2"; mirror
    ;;
games)
    grep -vE '^[[:space:]]*(#|$)' "$GAMES" 2>/dev/null | awk '{print $1, ($2==""?"performance":$2)}'
    ;;
addgame|setgame)
    is_pkg "$2" || { echo "bad package" >&2; exit 2; }
    m="${3:-performance}"; is_mode "$m" || { echo "bad mode" >&2; exit 2; }
    mkdir -p "$STATE"; touch "$GAMES"
    if awk -v p="$2" '$1==p{f=1} END{exit !f}' "$GAMES"; then
        awk -v p="$2" -v m="$m" '$1==p{print p, m; next} {print}' "$GAMES" | put_games
    else
        echo "$2 $m" >>"$GAMES"
    fi
    log "webui: game $2 -> $m"; mirror
    ;;
rmgame)
    is_pkg "$2" || { echo "bad package" >&2; exit 2; }
    awk -v p="$2" '$1!=p' "$GAMES" | put_games
    log "webui: game $2 removed"; mirror
    ;;
apps)
    # Installed user apps, for the "add game" picker
    SYT=15 sysrun pm list packages -3 | cut -d: -f2 | sort
    ;;
getconf)
    for k in $CONF_KEYS; do
        echo "$k=$(cfg "$k" "")"
    done
    ;;
setconf)
    r="$(conf_range "$2")" || { echo "unknown setting" >&2; exit 2; }
    is_num "$3" || { echo "not a number" >&2; exit 2; }
    set -- "$2" "$3" $r
    [ "$2" -ge "$3" ] && [ "$2" -le "$4" ] || { echo "out of range $3-$4" >&2; exit 2; }
    set_conf "$1" "$2"
    log "webui: $1=$2"; mirror
    ;;
log)
    n="${2:-120}"; is_num "$n" || n=120; [ "$n" -gt 1000 ] && n=1000
    tail -n "$n" "$LOG" 2>/dev/null
    ;;
diag)
    # Game detection check: what Android reports right now, saved for support
    out="$STATE/detect_check.txt"
    {
        echo "Ace6Perf detection check $(date '+%Y-%m-%d %H:%M:%S')  $(grep -m1 '^version=' "$MODDIR/module.prop")"
        echo "switcher running: $(daemon_running && echo yes || echo NO)  active=$(rd "$STATE/cur_mode")  game=$(rd "$STATE/cur_game")"
        dp="$(rd "$STATE/daemon.pid")"; hb="$(stat -c %Y "$STATE/heartbeat" 2>/dev/null)"
        echo "switcher pid=$dp alive=$([ -d "/proc/$dp" ] && echo yes || echo no) last check-in $(( $(date +%s) - ${hb:-0} ))s ago $(grep -m1 State /proc/$dp/status 2>/dev/null)"
        echo "all switcher pids: $(switcher_pids | tr '\n' ' ')"
        echo "switcher cgroups: $(tr '\n' ' ' <"/proc/$dp/cgroup" 2>/dev/null)"
        up="$(uperf_pids)"; echo "uperf pid=$up cgroups: $(tr '\n' ' ' <"/proc/${up%% *}/cgroup" 2>/dev/null)"
        echo "this check runs in: $(tr '\n' ' ' <"/proc/$$/cgroup" 2>/dev/null)"
        echo "boot reason: $(getprop sys.boot.reason) ($(boot_reason_kind))  guard: $(rd "$GUARD")"
        echo "media active now: $(media_active && echo yes || echo no)"
        echo "--- last switcher errors:"; tail -n 5 "$STATE/daemon.err" 2>/dev/null
        echo ""
        echo "== games list: pid / importance (0 focused, 100 visible, 200+ hidden) / cpuset"
        grep -vE '^[[:space:]]*(#|$)' "$GAMES" 2>/dev/null | while read -r pkg mode; do
            pid=""
            for q in $(cat /dev/cpuset/top-app/cgroup.procs /dev/cpuset/foreground/cgroup.procs /dev/cpuset/background/cgroup.procs 2>/dev/null); do
                n="$({ tr '\0' '\n' <"/proc/$q/cmdline"; } 2>/dev/null | head -n1)"
                [ "$n" = "$pkg" ] && { pid="$q"; break; }
            done
            [ -n "$pid" ] || pid="$(pidof "$pkg" 2>/dev/null)"
            if [ -n "$pid" ]; then
                p1="${pid%% *}"
                echo "$pkg ($mode): pid=$pid adj=$(rd /proc/$p1/oom_score_adj) cpuset=$(rd /proc/$p1/cpuset)"
            else
                echo "$pkg ($mode): not running"
            fi
        done
        echo ""
        echo "== top-app group"
        for pid in $(cat /dev/cpuset/top-app/cgroup.procs 2>/dev/null); do
            [ -r "/proc/$pid/cmdline" ] || continue
            n="$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | cut -c1-60)"; [ -n "$n" ] && echo "$pid $n"
        done | head -n 15
        echo ""
        echo "== visible windows"
        sysrun dumpsys window visible-apps | grep -oE '[a-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+/[A-Za-z0-9_.$]+' | sort -u | head -n 15
        echo ""
        echo "== activities"
        sysrun dumpsys activity activities | grep -E 'ResumedActivity|mFocusedApp|mFocusedWindow' | head -n 10
    } >"$out" 2>&1
    cat "$out"; mirror
    ;;
start)
    # Detach so the services outlive the WebUI's shell
    if command -v setsid >/dev/null 2>&1; then
        setsid sh "$MODDIR/script/start.sh" >/dev/null 2>&1 </dev/null &
    else
        nohup sh "$MODDIR/script/start.sh" >/dev/null 2>&1 </dev/null &
    fi
    i=0; while [ $i -lt 12 ]; do daemon_running && break; sleep 1; i=$((i+1)); done
    daemon_running && echo "running" || echo "not running"
    ;;
*)
    echo "usage: webui.sh status|setmode|games|addgame|setgame|rmgame|apps|getconf|setconf|log|diag|start" >&2
    exit 2
    ;;
esac
