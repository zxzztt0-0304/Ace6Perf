#!/system/bin/sh
# Probe the real sysfs layout of this phone and record what exists.
# Output: $STATE/detected.env (root-only), plus a human-readable report in the log.
MODDIR="${0%/script/*}"; . "$MODDIR/script/common.sh"

out="$STATE/detected.env"
: >"$out"
put() { printf "%s='%s'\n" "$1" "$2" >>"$out"; }

log "=== hardware probe ==="
log "model=$(getprop ro.product.model) device=$(getprop ro.product.device) platform=$(getprop ro.board.platform) soc=$(getprop ro.soc.model)"
log "android=$(getprop ro.build.version.release) sdk=$(getprop ro.build.version.sdk) rom=$(getprop ro.build.display.id) kernel=$(uname -r)"

# CPU clusters
for pol in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$pol" ] || continue
    log "cpufreq $(basename $pol): cpus=$(cat $pol/related_cpus) gov=$(cat $pol/scaling_governor) min=$(cat $pol/cpuinfo_min_freq) max=$(cat $pol/cpuinfo_max_freq)"
done
pols=""; for pol in /sys/devices/system/cpu/cpufreq/policy*; do [ -d "$pol" ] && pols="$pols${pol##*/} "; done
put POLICIES "$pols"
case "$pols" in
    "policy0 policy6 ") log "cluster layout OK: 6 perf + 2 prime (matches ace6.json)" ;;
    *) log "WARNING: cluster layout '$pols' differs from expected 'policy0 policy6'; uperf cpumasks may be off" ;;
esac

# GPU (Adreno / kgsl)
GPU=/sys/class/kgsl/kgsl-3d0
if [ -d "$GPU" ]; then
    put GPU "$GPU"
    log "gpu: model=$(cat $GPU/gpu_model 2>/dev/null) gov=$(cat $GPU/devfreq/governor 2>/dev/null) freqs=$(cat $GPU/devfreq/available_frequencies 2>/dev/null)"
    log "gpu: min_pwrlevel=$(cat $GPU/min_pwrlevel 2>/dev/null) max_pwrlevel=$(cat $GPU/max_pwrlevel 2>/dev/null) thermal_pwrlevel=$(cat $GPU/thermal_pwrlevel 2>/dev/null) idle_timer=$(cat $GPU/idle_timer 2>/dev/null)"
else
    log "gpu: kgsl-3d0 not found, GPU tweaks disabled"
fi

# Memory bus DCVS (DDR / LLCC / L3)
BUS=/sys/devices/system/cpu/bus_dcvs
if [ -d "$BUS" ]; then
    put BUS "$BUS"
    for d in DDR LLCC L3 DDRQOS; do
        [ -d "$BUS/$d" ] && log "bus $d: hw_min=$(cat $BUS/$d/hw_min_freq 2>/dev/null) hw_max=$(cat $BUS/$d/hw_max_freq 2>/dev/null) freqs=$(cat $BUS/$d/available_frequencies 2>/dev/null) voters=$(for v in $BUS/$d/*; do case "${v##*/}" in *freq*) ;; *) printf '%s ' "${v##*/}" ;; esac; done)"
    done
fi

# WALT scheduler
[ -d /proc/sys/walt ] && { put WALT /proc/sys/walt; log "walt: present, input_boost_ms=$(cat /proc/sys/walt/input_boost/input_boost_ms 2>/dev/null) sched_boost=$(cat /proc/sys/walt/sched_boost 2>/dev/null)"; }
[ -d /proc/sys/walt ] && log "walt: input_boost_freq=$(cat /proc/sys/walt/input_boost/input_boost_freq 2>/dev/null | tr '\n' ' ')"

# cgroups
[ -f /dev/cpuctl/top-app/cpu.uclamp.min ] && put CPUCTL /dev/cpuctl
log "cpuset: ta=$(cat /dev/cpuset/top-app/cpus 2>/dev/null) fg=$(cat /dev/cpuset/foreground/cpus 2>/dev/null) bg=$(cat /dev/cpuset/background/cpus 2>/dev/null) sysbg=$(cat /dev/cpuset/system-background/cpus 2>/dev/null)"
log "uclamp: top-app min=$(cat /dev/cpuctl/top-app/cpu.uclamp.min 2>/dev/null) bg max=$(cat /dev/cpuctl/background/cpu.uclamp.max 2>/dev/null)"

# Storage queues (UFS)
q=""
for b in /sys/block/sd[a-z]; do
    [ -f "$b/queue/read_ahead_kb" ] && q="$q $b/queue"
done
put QUEUES "$q"
[ -n "$q" ] && log "ufs: $(cat /sys/block/sda/queue/scheduler 2>/dev/null) readahead=$(cat /sys/block/sda/queue/read_ahead_kb 2>/dev/null)"

# OPlus touch panel game mode node
TP=""
for d in /proc/touchpanel /proc/touchpanel0 /proc/touchpanel1; do
    [ -f "$d/game_switch_enable" ] && { TP="$TP $d/game_switch_enable"; }
done
put TP "$TP"
[ -n "$TP" ] && log "touch: game node(s):$TP" || log "touch: no game_switch_enable node, touch tweak disabled"

# Screen state source
BL=""
for f in /sys/class/backlight/panel0-backlight/brightness /sys/class/backlight/*/brightness; do
    [ -f "$f" ] && { BL="$f"; break; }
done
put BACKLIGHT "$BL"
log "screen: backlight node=${BL:-none (will use dumpsys power)}"

# ColorOS / OPlus services: we only report them, never stop them
svc="$(getprop | grep -E '^\[init\.svc\.' | grep -iE 'orms|horae|thermal|oplus.*perf|power|gameopt|hypnus|athena|sched' | tr -d '[]' | tr '\n' ' ')"
log "oplus/vendor services (left running): $svc"
for m in oplus_bsp_sched_assist oplus_freq_qos_arbiter cpufreq_bouncing horae oplus_bsp_game_opt; do
    [ -d "/sys/module/$m" ] && log "kernel module present: $m"
done
[ -d /proc/oplus_scheduler ] && log "oplus scheduler: sched_assist=$(cat /proc/oplus_scheduler/sched_assist/sched_assist_enabled 2>/dev/null) (left alone)"

# Other modules that would fight us
for m in uperf asoul_affinity_opt scene_swap_controller fas-rs; do
    [ -d "/data/adb/modules/$m" ] && [ ! -f "/data/adb/modules/$m/disable" ] && log "WARNING: module '$m' is active and may conflict"
done
chmod 0600 "$out"
