# Things to verify on the phone

This build was not run on an Ace 6, so these are the checks that matter. After the
first boot (or Action button press), open the Log tab in Clynkx, or
`/sdcard/Android/ace6perf/ace6perf.log`. The first block shows what the probe found.

1. **Cluster layout.** The log should say `cluster layout OK: 6 perf + 2 prime`. A
   WARNING there means the cpu masks in ace6.json need changing.
2. **uperf starts.** The log should show `uperf running (pid …)`. If it shows ERROR,
   send `uperf_log.txt`. The binary is from 2024 and hasn't been tested on Android 17.
3. **One switcher.** Settings > Services should show the switcher running with the
   installed version. Press "Start services" twice quickly, then "Check game
   detection" on the Log tab: the line `all switcher pids:` must list exactly one pid.
4. **Power model watts** (2.6 W per perf core at 3.5 GHz, 4.0 W per prime core at
   4.3 GHz) are estimates. If games feel capped, raise `slowLimitPower` in the
   performance preset. If the phone gets hot fast, lower it.
5. **GPU floor.** Look for `gpu floor -> N MHz`. If you see `FAIL` lines for
   `devfreq/min_freq`, ColorOS is locking the node.
6. **Touch node.** Look for `touch: game node(s)`. If it says none, the Ace 6 uses
   a different path. Run `ls /proc/touchpanel*` and send it.
7. **Screen-off detection.** Turn the screen off for 10 s, turn it on, and check the
   log for `mode -> powersave`. With AOD on, the backlight may stay above 0. Say so
   if powersave never shows up.
8. **Music with the screen off.** Play music, turn the screen off, wait 20 s, turn it
   on. The log should show `screen off, but sound is playing … keeping normal speed`
   and `mode -> balance`. If it stays in powersave, run "Check game detection" while
   music plays and look at `media active now:`. Offloaded playback is only seen by
   the `dumpsys audio` check, whose strings differ between Android versions.
9. **Deep sleep.** With the screen off for 10 min on battery and nothing playing, the
   log should show `deep sleep on after N min`. Start a large download, turn the
   screen off for 10 min: it should show `deep sleep postponed: the network is busy`.
10. **Game detection.** Open a game from the list. You should see `mode -> performance`
    within about 2 s. If a game isn't detected, check its package name.
11. **Boot guard.** Reboot the phone from the power menu twice within 2 minutes of
    unlocking. The log should show `boot guard: the last restart was requested by you`
    and the module must stay on. If it shows `count 1` instead, send the
    `sys.boot.reason` value from the log line.
12. **Bus DCVS paths.** The `bus DDR/LLCC/L3` lines should list voters. If there are
    none, the memory tweaks were skipped (harmless).
13. **ColorOS fighting back.** `FAIL` lines, or values that change back on their own
    (compare `cat` on a node with the log), mean a ColorOS service owns that node.
14. **Temproot.** After a reboot and re-root, check that the log has a fresh
    `ace6perf start`. If it doesn't, press the Action button.
15. **Revert.** Disable the module in KernelSU. Within about 5 s the log should show
    `affinity reset on N app processes` and `revert complete`.
