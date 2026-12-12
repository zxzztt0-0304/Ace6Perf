#!/bin/bash
# Lint and test the module on a Linux box (no phone needed).
#   1. shell syntax + shellcheck, JSON and WebUI JavaScript parse
#   2. the shared helpers (start lock, switcher scan, boot reason, settings)
#   3. the WebUI backend (validation, settings, games list)
#   4. a short live run of the switcher against fake sysfs nodes
# Paths that only exist on Android are rewritten into a sandbox copy.
set -u
cd "$(dirname "$0")/.."
ROOT="$PWD"
fail=0
ok()   { echo "  ok   $*"; }
bad()  { echo "  FAIL $*"; fail=1; }
check(){ if eval "$2"; then ok "$1"; else bad "$1"; fi; }

echo "== 1. static checks"
for f in *.sh script/*.sh; do sh -n "$f" && ok "syntax $f" || bad "syntax $f"; done
if command -v shellcheck >/dev/null; then
    # SC3043: 'local' is fine on mksh and busybox ash, the two shells on Android.
    shellcheck -s sh -S warning -e SC3043,SC2034,SC2154 ./*.sh script/*.sh && ok shellcheck || bad shellcheck
else
    echo "  skip shellcheck (not installed)"
fi
python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' config/ace6.json && ok "ace6.json parses" || bad "ace6.json parses"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert {"version","versionCode","zipUrl","changelog"} <= set(d)' update.json && ok "update.json parses" || bad "update.json parses"
if command -v node >/dev/null; then
    node -e '
      const fs=require("fs");const h=fs.readFileSync("webroot/index.html","utf8");
      const m=h.match(/<script>([\s\S]*)<\/script>/);new Function(m[1].replace(/^\s*"use strict";/,""));
      const keys=[...m[1].matchAll(/\b([A-Z_]{6,}):\s*\d/g)].map(x=>x[1]);
      const sh=fs.readFileSync("script/webui.sh","utf8");
      const missing=[...new Set(keys)].filter(k=>!sh.includes(k));
      if(missing.length){console.error("settings used by the WebUI but unknown to webui.sh:",missing);process.exit(1)}
    ' && ok "WebUI JavaScript parses and every setting has a backend key" || bad "WebUI JavaScript"
else
    echo "  skip WebUI JavaScript (node not installed)"
fi
ver="$(grep -m1 '^version=' module.prop | cut -d= -f2)"
grep -q "\"version\": \"$ver\"" update.json && ok "update.json version matches module.prop ($ver)" || bad "update.json version ($ver)"
grep -q "^## $ver" CHANGELOG.md 2>/dev/null || grep -q "^## ${ver%-ace6}" CHANGELOG.md && ok "CHANGELOG has an entry for $ver" || bad "CHANGELOG entry for $ver"

echo "== 2. sandbox"
H="$(mktemp -d)"; trap 'rm -rf "$H"' EXIT
mkdir -p "$H/mod" "$H/data/adb" "$H/sdcard/Android" "$H/bin" "$H/sys/batt" "$H/sys/bl"
cp -a "$ROOT"/. "$H/mod/"
for c in top-app foreground background system-background restricted; do
    mkdir -p "$H/dev/cpuset/$c" "$H/dev/cpuctl/$c"; echo "0-7" >"$H/dev/cpuset/$c/cpus"; : >"$H/dev/cpuset/$c/cgroup.procs"
done
echo 0 >"$H/dev/cpuctl/top-app/cpu.uclamp.min"; echo 0 >"$H/dev/cpuctl/top-app/cpu.uclamp.latency_sensitive"
echo max >"$H/dev/cpuctl/background/cpu.uclamp.max"; echo max >"$H/dev/cpuctl/system-background/cpu.uclamp.max"
echo 80 >"$H/sys/batt/capacity"; echo Discharging >"$H/sys/batt/status"; echo 310 >"$H/sys/batt/temp"; echo 100 >"$H/sys/bl/brightness"
for f in "$H"/mod/script/*.sh "$H"/mod/*.sh; do
    sed -i -e "s#/data/adb/#$H/data/adb/#g" -e "s#/sdcard/#$H/sdcard/#g" -e "s#/dev/cpuset#$H/dev/cpuset#g" \
           -e "s#/dev/cpuctl#$H/dev/cpuctl#g" -e "s#/sys/class/power_supply/battery#$H/sys/batt#g" "$f"
done
cat >"$H/bin/getprop" <<EOF
#!/bin/sh
case "\$1" in sys.boot.reason) printf '%s\n' "\${FAKE_BOOT_REASON-reboot,userrequested}" ;; sys.boot_completed) echo 1 ;; *) echo "" ;; esac
EOF
printf '#!/bin/sh\necho "fake $0 $*" >>%s/syscalls.log\n[ "$1" = audio ] && cat %s/audio.txt 2>/dev/null\nexit 0\n' "$H" "$H" >"$H/bin/dumpsys"
cp "$H/bin/dumpsys" "$H/bin/cmd"; chmod +x "$H/bin/"*
export PATH="$H/bin:$PATH"
SH="${TEST_SHELL:-dash}"; command -v "$SH" >/dev/null || SH=sh
echo "  (shell: $SH)"

echo "== 3. helpers"
cat >"$H/helpers.sh" <<'EOF'
MODDIR=$H/mod; . $MODDIR/script/common.sh; init_state
r() { FAKE_BOOT_REASON="$1" boot_reason_kind; }
[ "$(r reboot,userrequested)" = user ] && [ "$(r kernel_panic,sysrq)" = crash ] && [ "$(r watchdog,apps)" = crash ] && [ "$(r '')" = unknown ] && [ "$(r weird)" = unknown ] && echo BOOT_OK
start_lock && echo LOCK1_OK
( . $MODDIR/script/common.sh; start_lock && echo LOCK2_ACQUIRED_BAD ) & sleep 2; kill $! 2>/dev/null; wait 2>/dev/null
start_unlock; [ -d "$LOCK" ] || echo UNLOCK_OK
mkdir -p "$LOCK"; echo 999999 >"$LOCK/pid"; start_lock && echo STALE_OK; start_unlock
mkdir -p $H/x/script; printf '#!/bin/sh\n( sleep 20 ) & sleep 20\n' >$H/x/script/daemon.sh
sh $H/x/script/daemon.sh & D1=$!; sh $H/x/script/daemon.sh & D2=$!; sleep 0.5
[ "$(switcher_pids | sort | tr '\n' ' ')" = "$(printf '%s\n%s\n' $D1 $D2 | sort | tr '\n' ' ')" ] && echo SCAN_OK
kill_other_switchers "$D1"; sleep 0.3; [ "$(switcher_pids | tr -d '\n')" = "$D1" ] && echo KEEP_OK
kill $D1 2>/dev/null; wait 2>/dev/null
touch "$STATE/STOP"; stop_file_present && echo STOP_OK; rm -f "$STATE/STOP"
cp $MODDIR/config/ace6perf.conf "$CONF"; [ "$(cfg_num GAME_HEAT_PLUS 9)" = 0 ] && [ "$(cfg MODE x)" = auto ] && echo CFG_OK
[ "$(net_bytes)" -ge 0 ] 2>/dev/null && echo NET_OK
EOF
out="$(H="$H" "$SH" "$H/helpers.sh" 2>&1)"
for t in BOOT_OK LOCK1_OK UNLOCK_OK STALE_OK SCAN_OK KEEP_OK STOP_OK CFG_OK NET_OK; do
    case "$out" in *"$t"*) ok "$t" ;; *) bad "$t" ;; esac
done
case "$out" in *LOCK2_ACQUIRED_BAD*) bad "second start got the lock" ;; *) ok "second start waited for the lock" ;; esac

echo "== 4. webui backend"
W="$SH $H/mod/script/webui.sh"
cp "$ROOT/config/ace6perf.conf" "$H/data/adb/ace6perf/ace6perf.conf"; cp "$ROOT/config/games.txt" "$H/data/adb/ace6perf/games.txt"
gc="$($W getconf)"
check "getconf lists every setting"     '[ "$(printf "%s\n" "$gc" | wc -l)" -eq 16 ] && printf "%s\n" "$gc" | grep -q "^GAME_HEAT_PLUS=0$"'
check "setconf in range"                '$W setconf GAME_HEAT_PLUS 3 && grep -q "^GAME_HEAT_PLUS=3$" "$H/data/adb/ace6perf/ace6perf.conf"'
check "setconf out of range refused"    '! $W setconf GAME_HEAT_PLUS 9 2>/dev/null'
check "setconf unknown key refused"     '! $W setconf PATH 1 2>/dev/null'
check "setconf non-number refused"      '! $W setconf POLL_SECONDS abc 2>/dev/null'
check "setmode bad value refused"       '! $W setmode root 2>/dev/null && $W setmode fast && grep -q "^MODE=fast$" "$H/data/adb/ace6perf/ace6perf.conf"'
$W addgame com.example.game fast && $W setgame com.mobile.legends balance && $W rmgame com.garena.game.codm; gl="$($W games)"
check "addgame / setgame / rmgame"      'printf "%s\n" "$gl" | grep -q "^com.example.game fast$" && printf "%s\n" "$gl" | grep -q "^com.mobile.legends balance$" && ! printf "%s\n" "$gl" | grep -q codm'
check "addgame bad package refused"     '! $W addgame "bad name;rm" 2>/dev/null && ! $W addgame ../x 2>/dev/null'
st="$($W status)"
check "status prints version"           'printf "%s\n" "$st" | grep -q "^version=$ver$"'
check "log is bounded"                  '$W log 999999 >/dev/null'

echo "== 5. switcher live run"
S="$H/data/adb/ace6perf"
cat >"$S/detected.env" <<EOF
POLICIES=''
GPU=''
BUS=''
WALT=''
CPUCTL='$H/dev/cpuctl'
QUEUES=''
TP=''
BACKLIGHT='$H/sys/bl/brightness'
EOF
cp "$ROOT/config/ace6perf.conf" "$S/ace6perf.conf"; cp "$ROOT/config/games.txt" "$S/games.txt"
sed -i 's/^POLL_SECONDS=.*/POLL_SECONDS=1/' "$S/ace6perf.conf"
: >"$S/ace6perf.log"; : >"$H/audio.txt"; : >"$H/syscalls.log"
MODDIR="$H/mod" "$SH" "$H/mod/script/daemon.sh" 2>"$S/daemon.err" & DP=$!
sleep 2.5
( exec -a com.mobile.legends sleep 60 ) & GP=$!
adj="$(cat /proc/$GP/oom_score_adj 2>/dev/null)"
if [ "${adj:-0}" != 0 ]; then
    echo 0 >/proc/$GP/oom_score_adj 2>/dev/null || sudo -n sh -c "echo 0 >/proc/$GP/oom_score_adj" 2>/dev/null || echo "  (cannot set the fake game's oom_score_adj to 0; it is $adj)"
fi
echo "  (fake game pid $GP, importance $(cat /proc/$GP/oom_score_adj 2>/dev/null))"
echo "$GP" >"$H/dev/cpuset/top-app/cgroup.procs"
sleep 3
kill "$GP" 2>/dev/null; : >"$H/dev/cpuset/top-app/cgroup.procs"
sleep 2
echo "state:started" >"$H/audio.txt"; echo 0 >"$H/sys/bl/brightness"
sleep 3
echo 100 >"$H/sys/bl/brightness"
sleep 2
kill "$DP" 2>/dev/null; sleep 1; wait 2>/dev/null
L="$S/ace6perf.log"
check "switcher started"                 'grep -q "switcher started" "$L"'
check "balance first"                    'grep -q "mode -> balance" "$L"'
check "game detected"                    'grep -q "detect: com.mobile.legends on screen" "$L"'
check "performance applied"              'grep -q "mode -> performance" "$L"'
check "15 s grace: no flip on game exit" '! sed -n "/detect: no game on screen/,/screen off/p" <(sed -n "/mode -> performance/,\$p" "$L") | grep -q "mode ->"'
check "screen off + audio = balance"     'grep -q "sound is playing" "$L" && tail -n 8 "$L" | grep -q "mode -> balance"'
check "exactly one dumpsys audio call"   '[ "$(grep -c "dumpsys audio" "$H/syscalls.log")" -eq 1 ]'
check "clean stderr"                     '[ ! -s "$S/daemon.err" ]'
check "clean exit"                       'grep -q "switcher exiting" "$L"'
[ "$fail" = 0 ] || { echo "--- switcher log"; cat "$L"; echo "--- stderr"; cat "$S/daemon.err"; }

echo
if [ "$fail" = 0 ]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED"; exit 1; fi
