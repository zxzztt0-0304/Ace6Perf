#!/system/bin/sh
# Mode switcher: game list in foreground -> performance (or per-game mode),
# screen off -> powersave, otherwise balance. Settings MODE=<x> pins a mode
# while the screen is on; the screen going off always wins (v2.5).
MODDIR="${0%/script/*}"; . "$MODDIR/script/common.sh"
. "$STATE/detected.env"
. "$MODDIR/script/tweaks.sh"
. "$MODDIR/script/trace.sh"

detach_from_app switcher
echo $$ >"$STATE/daemon.pid"
grep -m1 '^version=' "$MODDIR/module.prop" | cut -d= -f2 >"$STATE/daemon.ver"
: >"$STATE/heartbeat"
trap 'trace_end; doze_off; log "switcher exiting"' EXIT
trap 'log "switcher stopped (TERM signal)"; exit 0' TERM
trap '' HUP
started_at=$(date +%s); stable=0
GAMES="$GAMESF"
BATT=/sys/class/power_supply/battery

screen_on() {
    if [ -n "$BACKLIGHT" ]; then
        [ "$(cat "$BACKLIGHT" 2>/dev/null)" != "0" ]
    else
        sysrun dumpsys power | grep -q 'mWakefulness=Awake'
    fi
}

batt_pct() { cat "$BATT/capacity" 2>/dev/null || echo 0; }
charging() { case "$(cat "$BATT/status" 2>/dev/null)" in Charging|Full) return 0 ;; esac; return 1; }

# Settings are read once and again only when the file changes (one stat per
# tick instead of a dozen greps).
cfg_stamp=""
load_cfg() {
    local m; m="$(stat -c %Y "$CONF" 2>/dev/null)"
    [ "$m" = "$cfg_stamp" ] && return 0
    cfg_stamp="$m"
    C_MODE="$(cfg MODE auto)"
    C_POLL="$(cfg_num POLL_SECONDS 2)"; [ "$C_POLL" -lt 1 ] && C_POLL=1
    C_DEEP="$(cfg_num DEEP_SLEEP_MIN 10)"
    C_MEDIA="$(cfg_num MEDIA_KEEPS_AWAKE 1)"
    C_NETKB="$(cfg_num NET_BUSY_KBPS 20)"
}

# Deep sleep: after the screen has been off for a while, put Android straight
# into Doze instead of waiting for it to decide (it waits for the phone to lie
# still for a long time). Calls, alarms and high-priority chat messages still
# come through. Because Doze cuts network for most apps, it is postponed while
# sound is playing or the network is busy (a download, streaming), and lifted
# as soon as the charger goes in.
doze_off() {
    [ -f "$STATE/doze_forced" ] || return 0
    SYT=10 sysrun cmd deviceidle unforce >/dev/null
    rm -f "$STATE/doze_forced"
    log "deep sleep off"
}
doze_off

# Package name of a pid (its first cmdline word, without ":service" suffix)
pkg_of() { local n; n="$({ tr '\0' '\n' 2>/dev/null <"/proc/$1/cmdline"; } 2>/dev/null | head -n1)"; echo "${n%%:*}"; }

# Mode for a package in the games list, or nothing
mode_of() {
    local pkg mode
    while read -r pkg mode; do
        [ "$pkg" = "$1" ] || continue
        case "$mode" in fast|balance) echo "$mode" ;; *) echo performance ;; esac
        return
    done <"$GAMES"
}

# On screen = Android importance (oom_score_adj) 0 (focused) to 100 (visible
# behind a floating window or in split screen). 200+ = not on screen.
on_screen() {
    local adj; adj="$(cat "/proc/$1/oom_score_adj" 2>/dev/null)"
    case "$adj" in ''|*[!0-9-]*) return 1 ;; esac
    [ "$adj" -le 100 ]
}

# Set $last_game (mode) and $last_pkg for a game on screen, or empty.
# 1) keep following the game process found last time (cheap, no flicker);
# 2) otherwise look through the apps Android keeps in the top-app and
#    foreground groups (a floating window moves the game to foreground), but
#    only when that set of processes changed since the last look, or every
#    10th tick as a safety net. Opening a game always changes the set, so
#    detection is still immediate; sitting on the launcher costs ~1 fork.
game_mode() {
    local pid pkg m found="" fpid="" plist
    if [ -n "$game_pid" ] && [ "$(pkg_of "$game_pid")" = "$last_pkg" ] && on_screen "$game_pid"; then
        found="$last_pkg"; fpid="$game_pid"; m="$last_game"
        last_plist=""
    else
        plist="$(cat /dev/cpuset/top-app/cgroup.procs /dev/cpuset/foreground/cgroup.procs 2>/dev/null)"
        if [ "$plist" != "$last_plist" ] || [ $((tick % 10)) -eq 0 ]; then
            last_plist="$plist"
            for pid in $plist; do
                pkg="$(pkg_of "$pid")"
                case "$pkg" in ''|/*|*[!A-Za-z0-9._]*) continue ;; esac
                m="$(mode_of "$pkg")"
                [ -n "$m" ] || continue
                on_screen "$pid" || continue
                found="$pkg"; fpid="$pid"
                break
            done
        fi
    fi
    if [ -n "$found" ]; then
        last_pkg="$found"; last_game="$m"; game_pid="$fpid"
    else
        last_pkg=""; last_game=""; game_pid=""
    fi
    if [ "$found" != "$logged_pkg" ]; then
        logged_pkg="$found"
        if [ -n "$found" ]; then
            log "detect: $found on screen (pid $fpid, importance $(cat /proc/$fpid/oom_score_adj 2>/dev/null), cpuset $(cat /proc/$fpid/cpuset 2>/dev/null))"
        else
            log "detect: no game on screen"
        fi
    fi
}

cur=""
off_since=""; off_pct=""; off_chg=0; off_wait=none; heat_cut=0
media=0; media_tick=-99; net_prev=""; net_prev_t=""; net_busy=0
TRACE_ON=0; logged_pkg="-"; game_pid=""; last_plist=""; last_game=""; last_pkg=""; shown_pkg="-"; game_seen=""; tick=0; uperf_restarts=0
: >"$STATE/cur_game"
log "switcher started (pid $$)"
while true; do
    : >"$STATE/heartbeat"
    tick=$((tick + 1))
    # Disabling or removing the module in the manager = revert right away
    if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
        log "module disabled/removed in manager, reverting"
        sh "$MODDIR/script/revert.sh"
        exit 0
    fi
    # A newer start replaced this switcher but could not stop it: step aside
    if [ $((tick % 30)) -eq 0 ] && [ "$(cat "$STATE/daemon.pid" 2>/dev/null)" != "$$" ]; then
        log "switcher pid $$ is no longer the one on record, exiting"
        trap - EXIT
        exit 0
    fi
    load_cfg

    if screen_on; then son=1; else son=0; fi

    # Sound playing or a call with the screen off: looked at every 3rd tick
    # (about 15 s) while the screen is off, so music and voice chat get normal
    # speed instead of the screen-off budget, and deep sleep waits.
    if [ "$son" = 0 ]; then
        if [ "$C_MEDIA" = 1 ] && [ $((tick - media_tick)) -ge 3 ]; then
            media_tick=$tick
            if media_active; then
                [ "$media" = 1 ] || log "screen off, but sound is playing or a call is on: keeping normal speed"
                media=1
            else
                [ "$media" = 0 ] || log "screen off, sound stopped: saving power"
                media=0
            fi
        elif [ "$C_MEDIA" != 1 ]; then
            media=0
        fi
    else
        media=0
    fi

    pinned="$C_MODE"
    if [ "$son" = 0 ]; then
        # Screen off wins over a pinned mode: nobody wants the GPU floor and a
        # raised heat limit running in a pocket all night
        if [ "$media" = 1 ]; then want=balance; else want=powersave; fi
        game_seen=""
    else
        case "$pinned" in
            balance|powersave|performance|fast) want="$pinned" ;;
            *)
                # Games list edited (e.g. from the WebUI): look again
                gm_stamp="$(stat -c %Y "$GAMES" 2>/dev/null)"
                [ "$gm_stamp" != "$last_stamp" ] && { last_stamp="$gm_stamp"; game_pid=""; last_plist=""; }
                game_mode
                if [ -n "$last_game" ]; then
                    want="$last_game"; game_seen=$(date +%s)
                elif [ -n "$game_seen" ] && [ $(( $(date +%s) - game_seen )) -lt 15 ]; then
                    # Game briefly left the screen (loading, a popup, the notification
                    # shade): stay in game mode for 15 s instead of switching back and
                    # forth, which would rewrite GPU/memory/scheduler settings each time.
                    want="$cur"
                else
                    want=balance; game_seen=""
                fi
                ;;
        esac
    fi

    case "$pinned" in balance|powersave|performance|fast) pkg_now="" ;; *) pkg_now="$last_pkg"; [ "$son" = 1 ] || pkg_now="" ;; esac
    if [ "$pkg_now" != "$shown_pkg" ]; then
        echo "$pkg_now" >"$STATE/cur_game"; shown_pkg="$pkg_now"
    fi

    if [ -n "$want" ] && [ "$want" != "$cur" ]; then
        case "$want" in performance|fast) ;; *) trace_end ;; esac
        apply_mode "$want"
        case "$want" in performance|fast)
            [ "$TRACE_ON" = 1 ] || trace_begin "${last_pkg:-pinned}" "$want" ;;
        esac
        cur="$want"; heat_cut=0
    fi
    [ "$son" = 1 ] && trace_sample

    # Heat safety net: if the battery gets warm in a game, the heat limit goes
    # back to stock at once, and comes back after the phone has cooled down.
    case "$cur" in performance|fast)
        bt="$(cat "$BATT/temp" 2>/dev/null)"; bt="${bt:-0}"
        case "$bt" in *[!0-9-]*) bt=0 ;; esac
        if [ "$heat_cut" = 0 ] && [ "$bt" -ge 440 ] && [ -s "$GRP/heat" ]; then
            heat_off; heat_cut=1
            log "battery at $((bt / 10)) C: heat limit back to stock until it cools to 41 C"
        elif [ "$heat_cut" = 1 ] && [ "$bt" -le 410 ]; then
            heat_cut=0; log "battery cooled to $((bt / 10)) C"; heat_on
        fi
        ;;
    esac

    # Screen-off battery report and deep sleep
    if [ "$son" = 0 ]; then
        now=$(date +%s)
        if [ -z "$off_since" ]; then
            off_since=$now; off_pct=$(batt_pct); off_chg=0; off_wait=none
            net_prev=""; net_busy=0
        fi
        if charging; then
            off_chg=1
            doze_off     # the charger is in: let Android sync and update freely
        fi
        # Network activity since the last tick (a download, streaming)
        nb="$(net_bytes)"; case "$nb" in ''|*[!0-9]*) nb=0 ;; esac
        if [ -n "$net_prev" ] && [ "$now" -gt "$net_prev_t" ]; then
            rate=$(( (nb - net_prev) / (now - net_prev_t) ))
            if [ "$rate" -gt $((C_NETKB * 1024)) ]; then net_busy=1; else net_busy=0; fi
        fi
        net_prev=$nb; net_prev_t=$now
        if [ "$C_DEEP" -gt 0 ] && [ ! -f "$STATE/doze_forced" ] && [ "$off_chg" = 0 ] && [ $((now - off_since)) -ge $((C_DEEP * 60)) ]; then
            if [ "$media" = 1 ]; then
                [ "$off_wait" = media ] || log "deep sleep postponed: sound is playing or a call is on"
                off_wait=media
            elif [ "$net_busy" = 1 ]; then
                [ "$off_wait" = network ] || log "deep sleep postponed: the network is busy ($((rate / 1024)) KB/s)"
                off_wait=network
            else
                out="$(SYT=10 sysrun cmd deviceidle force-idle deep | head -n1)"
                : >"$STATE/doze_forced"
                log "deep sleep on after $(( (now - off_since) / 60 )) min with the screen off ($out)"
            fi
        fi
    elif [ -n "$off_since" ]; then
        doze_off
        now=$(date +%s); dur=$((now - off_since)); pct=$(batt_pct)
        if [ "$dur" -ge 600 ]; then
            echo "$now $dur $off_pct $pct $off_chg $off_wait" >"$STATE/sleep_report"
            if [ "$off_chg" = 1 ]; then
                log "screen-off report: $((dur / 3600))h $((dur % 3600 / 60))m, charged during it"
            else
                used=$((off_pct - pct)); [ "$used" -lt 0 ] && used=0
                log "screen-off report: $((dur / 3600))h $((dur % 3600 / 60))m, battery $off_pct% -> $pct% (used $used%), deep sleep wait: $off_wait"
            fi
        fi
        off_since=""
    fi

    if [ "$stable" = 0 ] && [ $(( $(date +%s) - started_at )) -ge 120 ]; then
        guard_mark_stable; stable=1
        log "running 2 minutes without a restart: boot guard cleared"
    fi

    # uperf watchdog: if it died (e.g. its config was deleted), bring it back,
    # at most 3 times per boot, and re-apply the current mode so the cpusets
    # uperf writes at start-up match what the mode wants.
    if [ $((tick % 15)) -eq 0 ] && [ -z "$(uperf_pids)" ] && [ "$uperf_restarts" -lt 3 ]; then
        uperf_restarts=$((uperf_restarts + 1))
        log "uperf is not running, restarting it (try $uperf_restarts of 3)"
        if up="$(start_uperf)"; then
            log "uperf is back (pid $up)"
            [ -n "$cur" ] && apply_mode "$cur"
        else
            log "ERROR: uperf did not come back, see uperf_log.txt"
        fi
    fi

    # Every ~30 s: copy logs out to /sdcard and take in your edits, in the
    # background with time limits, so a stuck /sdcard can never stop the switcher
    if [ $((tick % 15)) -eq 1 ] && ! pid_alive "$sync_pid"; then
        ( sync_in; sync_out ) &
        sync_pid=$!
    fi

    # Screen off: a slower beat is plenty (and keeps the media check cheap)
    if [ "$son" = 0 ]; then sleep 5; else sleep "$C_POLL"; fi
done
