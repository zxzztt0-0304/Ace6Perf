#!/system/bin/sh
# Tweak sets. Source after common.sh and $STATE/detected.env.
# Groups: "base" = applied once while the module runs,
#         "mode" = rewritten on every mode change (restored first, then reapplied).

apply_base() {
    log "=== base tweaks ==="
    # inotify headroom for uperf's file watcher
    kset /proc/sys/fs/inotify/max_queued_events 1048576
    kset /proc/sys/fs/inotify/max_user_watches 1048576
    kset /proc/sys/fs/inotify/max_user_instances 1024

    # Fewer wakeups for writeback and vm stats = less idle drain
    kset /proc/sys/vm/dirty_background_ratio 10
    kset /proc/sys/vm/dirty_ratio 30
    kset /proc/sys/vm/dirty_expire_centisecs 3000
    kset /proc/sys/vm/dirty_writeback_centisecs 3000
    kset /proc/sys/vm/stat_interval 10
    # zram: read single pages, no swap readahead clusters
    kset /proc/sys/vm/page-cluster 0
    # keep dentries/inodes a bit longer so app relaunches hit cache
    kset /proc/sys/vm/vfs_cache_pressure 80
    # NOTE: swappiness, zram size and ColorOS hybridswap are left to ColorOS.

    kset /proc/sys/kernel/sched_schedstats 0

    # UFS queues: no entropy harvesting, no per-IO accounting overhead
    for q in $QUEUES; do
        kset "$q/add_random" 0
        kset "$q/iostats" 0
    done

    # One booster only: uperf already boosts on touch, so mute WALT's
    # kernel input boost (it pins every touch at high clocks).
    if [ "$(cfg_num TAME_KERNEL_BOOST 0)" = "1" ] && [ -n "$WALT" ]; then
        kset /proc/sys/walt/input_boost/input_boost_ms 0
        kset /proc/sys/walt/input_boost/sched_boost_on_input 0
    fi
}

# Smallest available frequency >= pct% of the highest one
_pick_freq() {
    local list="$1" pct="$2" max=0 f best=""
    for f in $list; do [ "$f" -gt "$max" ] && max=$f; done
    [ "$max" -gt 0 ] || return 1
    local target=$((max / 100 * pct))
    for f in $list; do
        if [ "$f" -ge "$target" ] && { [ -z "$best" ] || [ "$f" -lt "$best" ]; }; then best=$f; fi
    done
    echo "$best"
}

_game_gpu() {
    [ -n "$GPU" ] || return
    local pct freqs fl
    pct="$(cfg_num GPU_GAME_FLOOR_PCT 30)"
    [ "$pct" -gt 0 ] || return
    [ "$pct" -gt 80 ] && pct=80
    freqs="$(cat $GPU/devfreq/available_frequencies 2>/dev/null)"
    fl="$(_pick_freq "$freqs" "$pct")" || return
    [ -n "$fl" ] || return
    kset "$GPU/devfreq/min_freq" "$fl" mode
    kset "$GPU/min_clock_mhz" "$((fl / 1000000))" mode
    log "  gpu floor -> $((fl / 1000000)) MHz (${pct}% of max)"
}

_game_bus() {
    [ -n "$BUS" ] || return
    local d v hw freqs fl
    # Remove any software ceiling below hardware max on DDR/LLCC/L3 voters
    for d in DDR LLCC L3; do
        hw="$(cat $BUS/$d/hw_max_freq 2>/dev/null)"
        [ -n "$hw" ] || continue
        for v in $BUS/$d/*/max_freq; do kset "$v" "$hw" mode; done
    done
    # Optional DDR floor (off by default: costs battery, helps 1% lows)
    local pct; pct="$(cfg_num DDR_GAME_FLOOR_PCT 0)"
    if [ "$pct" -gt 0 ]; then
        freqs="$(cat $BUS/DDR/available_frequencies 2>/dev/null)"
        fl="$(_pick_freq "$freqs" "$pct")" || return
        for v in $BUS/DDR/*/min_freq; do kset "$v" "$fl" mode; done
    fi
}

# Screen off: background work runs on 2 cores and system helpers on 4, so the
# other cores (and both prime cores) can stay in deep sleep. The values uperf
# set are saved first and put back when the screen turns on.
_few_cores_on() {
    local c f
    : >"$STATE/fewcores"
    for c in background:0-1 system-background:0-3; do
        f="/dev/cpuset/${c%%:*}/cpus"
        [ -f "$f" ] || continue
        printf '%s\t%s\n' "$f" "$(cat "$f")" >>"$STATE/fewcores"
        echo "${c#*:}" >"$f" 2>/dev/null && log "  set $f = ${c#*:}" || log "  FAIL $f = ${c#*:}"
    done
}
_few_cores_off() {
    local f v
    [ -f "$STATE/fewcores" ] || return 0
    while IFS="$(printf '\t')" read -r f v; do
        [ -n "$f" ] && [ -n "$v" ] && echo "$v" >"$f" 2>/dev/null && log "  restore $f = $v"
    done <"$STATE/fewcores"
    rm -f "$STATE/fewcores"
}

# Game heat limit: while a game is on screen, the chip's own "slow down" points
# (passive trip points of the CPU and GPU sensors, normally about 95 C) are moved
# up by GAME_HEAT_PLUS degrees, never past 100 C. Shutdown ("critical") and "hot"
# points, ColorOS thermal services and battery protection are never touched.
# Undone when the game closes, and by the switcher if the battery gets too warm.
heat_on() {
    local up z t tp v n ok=0 bad=0
    up="$(cfg_num GAME_HEAT_PLUS 3)"; [ "$up" -gt 0 ] || return 0; [ "$up" -gt 5 ] && up=5
    KQUIET=1
    for z in /sys/class/thermal/thermal_zone*; do
        case "$(cat "$z/type" 2>/dev/null)" in *cpu*|*gpu*) ;; *) continue ;; esac
        for tp in "$z"/trip_point_*_temp; do
            [ -f "$tp" ] || continue
            [ "$(cat "${tp%_temp}_type" 2>/dev/null)" = "passive" ] || continue
            if _in_backup "$tp"; then v="$(_backup_val "$tp")"; else v="$(cat "$tp" 2>/dev/null)"; fi
            case "$v" in ''|*[!0-9]*) continue ;; esac
            [ "$v" -ge 85000 ] && [ "$v" -le 97000 ] || continue
            n=$((v + up * 1000)); [ "$n" -gt 100000 ] && n=100000
            if kset "$tp" "$n" heat; then ok=$((ok + 1)); else bad=$((bad + 1)); fi
        done
    done
    KQUIET=""
    if [ "$bad" -gt 0 ]; then
        log "  game heat limit +${up} C: $ok slow-down points raised, $bad refused by the kernel"
    else
        log "  game heat limit +${up} C: $ok slow-down points raised"
    fi
    [ "$ok" -gt 0 ]
}
heat_off() {
    [ -s "$GRP/heat" ] || return 0
    KQUIET=1; restore_group heat; KQUIET=""
    log "  game heat limit back to stock"
}

apply_mode() {
    local m="$1"
    log "=== mode -> $m ==="
    _few_cores_off
    heat_off
    restore_group mode
    case "$m" in
        performance|fast)
            _game_gpu
            _game_bus
            if [ -n "$CPUCTL" ]; then
                kset /dev/cpuctl/top-app/cpu.uclamp.min "$(cfg_num TOPAPP_UCLAMP_MIN_GAME 15)" mode
                kset /dev/cpuctl/top-app/cpu.uclamp.latency_sensitive 1 mode
                kset /dev/cpuctl/background/cpu.uclamp.max "$(cfg_num BG_UCLAMP_MAX_GAME 40)" mode
            fi
            for q in $QUEUES; do kset "$q/read_ahead_kb" "$(cfg_num READAHEAD_GAME 512)" mode; done
            if [ "$(cfg_num TOUCH_GAME_MODE 1)" = "1" ]; then
                for t in $TP; do kset "$t" 1 mode; done
            fi
            # (v2.3: no WALT sched_boost in fast. On this chip it pushed every busy
            # thread onto the 2 prime cores, which crowded the game and ran them hot.)
            heat_on
            ;;
        balance)
            if [ -n "$CPUCTL" ]; then
                local d s; d="$(cfg_num BG_UCLAMP_MAX_DAILY 60)"; s=$((d + 20)); [ "$s" -gt 100 ] && s=100
                kset /dev/cpuctl/background/cpu.uclamp.max "$d" mode
                # system helpers that run in the background get a looser cap
                kset /dev/cpuctl/system-background/cpu.uclamp.max "$s" mode
            fi
            for q in $QUEUES; do kset "$q/read_ahead_kb" "$(cfg_num READAHEAD_DAILY 128)" mode; done
            ;;
        powersave)
            if [ -n "$CPUCTL" ]; then
                kset /dev/cpuctl/background/cpu.uclamp.max "$(cfg_num BG_UCLAMP_MAX_SAVE 30)" mode
                kset /dev/cpuctl/system-background/cpu.uclamp.max "$(cfg_num BG_UCLAMP_MAX_SAVE 30)" mode
            fi
            for q in $QUEUES; do kset "$q/read_ahead_kb" "$(cfg_num READAHEAD_DAILY 128)" mode; done
            [ "$(cfg_num SCREENOFF_FEW_CORES 1)" = "1" ] && _few_cores_on
            ;;
    esac
    # Tell uperf (it watches this file with inotify)
    echo "$m" >"$STATE/cur_powermode.txt"
    echo "$m" >"$STATE/cur_mode"
}
