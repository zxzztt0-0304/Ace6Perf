#!/system/bin/sh
# KernelSU / Magisk installer for Ace 6 Perf
USERDIR=/sdcard/Android/ace6perf

ui_print " "
ui_print "  Ace 6 Perf  (Uperf, tuned for OnePlus Ace 6 / SM8750)"
ui_print "  ------------------------------------------------------"

platform="$(getprop ro.board.platform)"
soc="$(getprop ro.soc.model)"
model="$(getprop ro.product.model)"
ui_print "- Device: $model  platform=$platform  soc=$soc"

case "$soc" in
    SM8750*) ;;
    *)
        if [ "$platform" != "sun" ]; then
            abort "! This build only supports Snapdragon 8 Elite (SM8750). Found: $soc / $platform"
        fi
        ;;
esac
case "$model" in
    PLQ110) ui_print "- OnePlus Ace 6 confirmed" ;;
    *) ui_print "! Not a PLQ110. SoC matches so it will install, but tuning targets the Ace 6." ;;
esac

[ "$KSU" = "true" ] && ui_print "- KernelSU $KSU_VER ($KSU_VER_CODE)" || ui_print "- Not KernelSU; Magisk should also work"

# The original Uperf Game Turbo (id "uperf") and the A-SOUL module it installs
# would fight this one. Game Turbo also overlays MediaTek vendor files and a
# system.prop, which don't belong on a Snapdragon ColorOS phone.
for old in uperf asoul_affinity_opt; do
    if [ -d "/data/adb/modules/$old" ] && [ ! -f "/data/adb/modules/$old/disable" ]; then
        touch "/data/adb/modules/$old/disable"
        ui_print "! Disabled conflicting module '$old' (re-enable it in the manager if you want it back)"
    fi
done

# User files. Since v2.4 the copy the module actually reads lives in
# /data/adb/ace6perf; the /sdcard copy is yours to edit. Both are upgraded.
STATEDIR=/data/adb/ace6perf
mkdir -p "$USERDIR"
CONF="$USERDIR/ace6perf.conf"; GAMES="$USERDIR/games.txt"
upgrade_conf() {   # <conf file>
    local c="$1"
    [ -f "$c" ] || return 0
    if grep -q '^CONF_VERSION=2' "$c"; then
        # v1.2-v1.4 -> v1.5: keep every choice, only give the phone its own touch boost back
        sed -i -e 's/^TAME_KERNEL_BOOST=.*/TAME_KERNEL_BOOST=0/' -e 's/^CONF_VERSION=2/CONF_VERSION=3/' "$c"
    fi
    if grep -q '^CONF_VERSION=3' "$c"; then
        # v1.5-v2.1 -> v2.2: add the battery settings
        sed -i 's/^CONF_VERSION=3/CONF_VERSION=4/' "$c"
        grep -q '^SCREENOFF_FEW_CORES=' "$c" || echo "SCREENOFF_FEW_CORES=1" >>"$c"
        grep -q '^DEEP_SLEEP_MIN=' "$c" || echo "DEEP_SLEEP_MIN=10" >>"$c"
        grep -q '^GAME_HEAT_PLUS=' "$c" || echo "GAME_HEAT_PLUS=3" >>"$c"
    fi
    if grep -q '^CONF_VERSION=4' "$c"; then
        # v2.2-v2.4 -> v2.5: music/calls keep normal speed with the screen off,
        # deep sleep waits for a busy network. Your heat-limit choice is kept.
        sed -i 's/^CONF_VERSION=4/CONF_VERSION=5/' "$c"
        grep -q '^MEDIA_KEEPS_AWAKE=' "$c" || echo "MEDIA_KEEPS_AWAKE=1" >>"$c"
        grep -q '^NET_BUSY_KBPS=' "$c" || echo "NET_BUSY_KBPS=20" >>"$c"
    fi
}
if [ -f "$CONF" ] && ! grep -qE '^CONF_VERSION=[2-9]' "$CONF"; then
    # Upgrade from v1.0/v1.1: switch to the new recommended settings, keep the mode
    cp -f "$CONF" "$CONF.bak"
    oldmode="$(grep -m1 '^MODE=' "$CONF" | cut -d= -f2 | tr -cd 'a-z')"
    cp -f "$MODPATH/config/ace6perf.conf" "$CONF"
    [ -n "$oldmode" ] && sed -i "s/^MODE=.*/MODE=$oldmode/" "$CONF"
    ui_print "- Settings set to the new recommended values (old ones saved as ace6perf.conf.bak)"
    if [ -f "$GAMES" ]; then
        # New list for Mobile Legends + CODM, plus any game you added yourself
        cp -f "$GAMES" "$GAMES.bak"
        v1_defaults=" com.miHoYo.GenshinImpact com.miHoYo.Yuanshen com.HoYoverse.hkrpgoversea com.miHoYo.hkrpg com.HoYoverse.Nap com.miHoYo.Nap com.kurogame.wutheringwaves.global com.kurogame.mingchao com.tencent.ig com.pubg.imobile com.tencent.tmgp.pubgmhd com.tencent.tmgp.sgame com.levelinfinite.sgameGlobal com.mobile.legends com.garena.game.codm com.activision.callofduty.shooter com.tencent.tmgp.cod com.dts.freefireth com.dts.freefiremax com.supercell.brawlstars com.supercell.clashroyale com.riotgames.league.wildrift com.tencent.lolm com.netease.party com.miHoYo.bh3.global com.YoStarEN.Arknights com.hypergryph.arknights com.roblox.client com.mojang.minecraftpe com.ea.gp.fifamobile com.primatelabs.geekbench6 com.antutu.ABenchMark com.futuremark.dmandroid.application "
        cp -f "$MODPATH/config/games.txt" "$GAMES.new"
        added=""
        while read -r pkg mode; do
            case "$pkg" in ''|\#*) continue ;; esac
            case "$v1_defaults" in *" $pkg "*) continue ;; esac
            grep -q "^${pkg}[[:space:]]" "$GAMES.new" && continue
            [ -z "$added" ] && { echo "" >>"$GAMES.new"; echo "# Added by you" >>"$GAMES.new"; added=1; }
            echo "$pkg ${mode:-performance}" >>"$GAMES.new"
        done <"$GAMES"
        mv -f "$GAMES.new" "$GAMES"
        ui_print "- Game list set to Mobile Legends + CODM (old list saved as games.txt.bak)"
    fi
fi
before="$(grep -m1 '^CONF_VERSION=' "$CONF" 2>/dev/null)"
upgrade_conf "$CONF"
upgrade_conf "$STATEDIR/ace6perf.conf"
after="$(grep -m1 '^CONF_VERSION=' "$CONF" 2>/dev/null)"
[ -n "$before" ] && [ "$before" != "$after" ] && ui_print "- Settings upgraded ($before -> $after), your choices are kept"
for f in games.txt ace6perf.conf; do
    [ -f "$USERDIR/$f" ] || cp -f "$MODPATH/config/$f" "$USERDIR/$f"
done
# A stale start lock from a previous version must not block the first start
rm -rf "$STATEDIR/start.lock"

if [ -d /data/adb/modules/ExtremeGT ] && [ ! -f /data/adb/modules/ExtremeGT/remove ]; then
    ui_print " "
    ui_print "! ExtremeGT is installed. Ace6Perf now has its own safe game heat"
    ui_print "! limit. Please remove ExtremeGT in KernelSU, then reboot."
    ui_print " "
fi

# Fresh install/update: forget any old boot-guard count (v1.4-v1.6 counted
# every manual start, which could switch the module off by mistake)
rm -f /data/adb/ace6perf/bootguard "$USERDIR/BOOT_GUARD.txt"

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/bin/uperf" 0 0 0755 u:object_r:system_file:s0
for f in "$MODPATH"/service.sh "$MODPATH"/action.sh "$MODPATH"/uninstall.sh "$MODPATH"/script/*.sh; do
    set_perm "$f" 0 0 0755
done

ui_print " "
ui_print "- Games list : $USERDIR/games.txt"
ui_print "- Settings   : $USERDIR/ace6perf.conf"
ui_print "- Log        : $USERDIR/ace6perf.log"
ui_print "- Nothing is written to boot/system/vendor. All changes are in RAM."
ui_print "- On temproot: if it is not running after a reboot, re-root and"
ui_print "  press the module's Action button once to start it."
ui_print " "
