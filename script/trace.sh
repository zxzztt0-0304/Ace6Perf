#!/system/bin/sh
# Game session recorder. Sourced by daemon.sh. While a game mode is active it
# appends one line every poll (about 2 s) to game_trace.csv, using only cheap
# file reads (no extra process). When the game closes it writes a short
# summary to the log so throttling vs. scheduling problems can be told apart.

TRACE="$STATE/game_trace.csv"
P0=/sys/devices/system/cpu/cpufreq/policy0
P6=/sys/devices/system/cpu/cpufreq/policy6

_mhz() { local v; v="$(cat "$1" 2>/dev/null)"; case "$v" in ''|*[!0-9]*) echo 0 ;; *) echo $((v / 1000)) ;; esac; }
_num() { local v; v="$(cat "$1" 2>/dev/null)"; case "$v" in ''|*[!0-9-]*) echo 0 ;; *) echo "$v" ;; esac; }

# Hottest of a list of thermal zones, in whole C
_hot() {
    local z v m=0
    for z in $1; do
        v="$(cat "$z/temp" 2>/dev/null)"
        case "$v" in ''|*[!0-9]*) continue ;; esac
        [ "$v" -gt "$m" ] && m=$v
    done
    [ "$m" -gt 1000 ] && m=$((m / 1000))
    echo "$m"
}

trace_begin() {
    local z t
    CPU_ZONES=""; GPU_ZONES=""
    for z in /sys/class/thermal/thermal_zone*; do
        t="$(cat "$z/type" 2>/dev/null)"
        case "$t" in *cpu*) CPU_ZONES="$CPU_ZONES $z" ;; *gpu*) GPU_ZONES="$GPU_ZONES $z" ;; esac
    done
    HW0="$(_mhz $P0/cpuinfo_max_freq)"; HW6="$(_mhz $P6/cpuinfo_max_freq)"
    GPUHW=0
    for f in $(cat "$GPU/devfreq/available_frequencies" 2>/dev/null); do
        [ "$((f / 1000000))" -gt "$GPUHW" ] && GPUHW=$((f / 1000000))
    done
    [ -f "$TRACE" ] && mv -f "$TRACE" "$TRACE.old"
    echo "# game=$1 mode=$2 start=$(date '+%m-%d %H:%M:%S') cpu0_hw=$HW0 cpu6_hw=$HW6 gpu_hw=$GPUHW" >"$TRACE"
    echo "sec,mode,c0cur,c0cap,c6cur,c6cap,gpucur,gpucap,gpulvl_thermal,gpubusy,cpuC,gpuC,battC,heatplus" >>"$TRACE"
    TRACE_T0=$(date +%s); TRACE_ON=1; TRACE_N=0
    log "game recorder on ($1)"
}

trace_sample() {
    [ "$TRACE_ON" = 1 ] || return 0
    TRACE_N=$((TRACE_N + 1))
    [ "$TRACE_N" -gt 5400 ] && return 0   # ~3 h cap
    local hp=0 bt
    [ -s "$GRP/heat" ] && hp=1
    bt="$(_num /sys/class/power_supply/battery/temp)"
    echo "$(( $(date +%s) - TRACE_T0 )),$cur,$(_mhz $P0/scaling_cur_freq),$(_mhz $P0/scaling_max_freq),$(_mhz $P6/scaling_cur_freq),$(_mhz $P6/scaling_max_freq),$(( $(_num $GPU/devfreq/cur_freq) / 1000000 )),$(( $(_num $GPU/devfreq/max_freq) / 1000000 )),$(_num $GPU/thermal_pwrlevel),$(_num $GPU/gpu_busy_percentage),$(_hot "$CPU_ZONES"),$(_hot "$GPU_ZONES"),$((bt / 10)),$hp" >>"$TRACE"
}

trace_end() {
    [ "$TRACE_ON" = 1 ] || return 0
    TRACE_ON=0
    local s
    s="$(awk -F, -v h0="$HW0" -v h6="$HW6" -v gh="$GPUHW" '
        NR<=2 {next}
        { n++; c6+=$5; c0+=$3; g+=$7; b+=$10
          if (h6>0 && $6<h6) cap6++; if (h0>0 && $4<h0) cap0++
          if ($9>0 || (gh>0 && $8>0 && $8<gh)) gcap++
          if ($10>=95) gbound++
          if (lo6==""||$6<lo6) lo6=$6; if (lo0==""||$4<lo0) lo0=$4
          if ($11>mc) mc=$11; if ($12>mg) mg=$12; if ($13>mb) mb=$13; last=$1 }
        END { if (!n) { print "no samples"; exit }
          printf "%dm%02ds | prime avg %d MHz, capped %d%% of the time (lowest cap %d of %d) | perf cores avg %d MHz, capped %d%% (lowest %d of %d) | GPU avg %d MHz, busy %d%%, maxed out %d%% of the time, heat-capped %d%% | hottest CPU %d C, GPU %d C, battery %d C",
            last/60, last%60, c6/n, 100*cap6/n, lo6, h6, c0/n, 100*cap0/n, lo0, h0, g/n, b/n, 100*gbound/n, 100*gcap/n, mc, mg, mb }' "$TRACE" 2>/dev/null)"
    log "game session summary: $s"
    echo "# summary: $s" >>"$TRACE"
}
