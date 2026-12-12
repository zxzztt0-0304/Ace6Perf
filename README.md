# Ace 6 Perf v2.5

A KernelSU module built from Uperf Game Turbo 1.51 and cut down to one phone:
OnePlus Ace 6 (PLQ110, Snapdragon 8 Elite SM8750, Android 17 / ColorOS 17).

Everything is applied at runtime to `/proc`, `/sys` and `/dev/cgroup` files. Nothing
is written to boot, system or vendor. The module has no `system/` folder and ships
`skip_mount`, so it mounts nothing. A reboot always gives you stock behaviour back.

Version history is in [CHANGELOG.md](CHANGELOG.md). Things to check on the phone are
in [VERIFY.md](VERIFY.md).

## How it works

1. **uperf daemon** (`bin/uperf`, unchanged from Game Turbo) runs the CPU frequency
   model, touch/launch boosts and thread placement, using `config/ace6.json`.
2. **Mode switcher** (`script/daemon.sh`) checks every 2 seconds (5 with the screen off):
   * screen off -> `powersave`; with music, a podcast, voice chat or a call going,
     `balance` instead, so sound never stutters
   * a package from `games.txt` is in the foreground -> `performance` (or the mode
     written next to it)
   * otherwise -> `balance`
   It tells uperf the mode and applies the matching kernel tweaks below.
3. **Probe** (`script/detect.sh`) reads the real sysfs layout at every start and logs
   it. Tweaks whose files do not exist are skipped.
4. **Revert**: each file's original value is saved before the first write, per boot
   (`/data/adb/ace6perf/backup.tsv`). Disabling the module in KernelSU reverts
   everything within a few seconds, with no reboot needed.
5. **Guardian** (`script/guardian.sh`): a one-line-a-minute loop that restarts the
   switcher if it ever stops checking in, and reverts if the module is turned off
   while the switcher is already dead.

Only one start can run at a time. The WebUI, the Action button, the guardian and the
boot start all go through the same lock, and any switcher that is not the one on
record is stopped, so there is never more than one switcher.

## Clynkx WebUI

Tap the module in KernelSU to open **Clynkx**. It has four tabs:

* **Status**: the mode running now and why (game on screen, screen off, or pinned),
  a tap-to-pick mode list (auto, performance, balance, powersave, fast), prime clock,
  GPU clock, battery temperature, live bars for all 8 cores with real load, battery
  draw right now, the last screen-off report, and the last log lines.
* **Games**: your game list. Tap a game's mode to cycle Boost > Max > No boost,
  tap the cross twice to remove it, and search installed apps to add one.
* **Settings**: every setting as a plain-language choice (for example "Game smoothness:
  Off / Smooth / Extra smooth"), with the recommended one marked "best", a
  "Use the best settings" button, and a "Start services" button for temproot.
* **Log**: the full `ace6perf.log` and a "Check game detection" button that writes
  `detect_check.txt` for support.

The WebUI only runs `script/webui.sh`, which checks every value (package names, modes,
setting ranges) before it writes anything. It edits the same `games.txt` and
`ace6perf.conf` you can edit by hand. Game list changes apply within one check
interval. Setting changes apply on the next mode change.

## Files on the phone

| Path | What |
|---|---|
| `/data/adb/ace6perf/` | root-only state the module runs from: settings, games list, log, backups, generated uperf config |
| `/sdcard/Android/ace6perf/games.txt` | your copy of the game list (edit freely, picked up within 30 s) |
| `/sdcard/Android/ace6perf/ace6perf.conf` | your copy of the settings (read as data, never executed) |
| `/sdcard/Android/ace6perf/ace6perf.log` | copy of the log: everything detected, set, failed and restored |
| `/sdcard/Android/ace6perf/game_trace.csv` | the game recorder (one line every 2 s while a game is on) |
| `/sdcard/Android/ace6perf/uperf_log.txt` | uperf's own log |

The `/sdcard` copies are refreshed about every 30 s with a 5 s time limit, because
`/sdcard` is served by an app that ColorOS can freeze. The module itself never waits
on it.

**Action button** in KernelSU cycles `auto > performance > balance > powersave > auto`,
starts the services if they aren't running, and shows status. A pinned mode applies
while the screen is on; with the screen off the phone always rests.

## Modes

| Mode | When | uperf CPU budget | Kernel tweaks |
|---|---|---|---|
| `balance` | daily use, and screen off with sound playing | 2.5 W sustained / 7 W burst, lower margin, slower idle sampling | background `uclamp.max` 60, system-background 80, readahead 128 KB |
| `powersave` | screen off | 0.6 W / 1.2 W | background and system-background `uclamp.max` 30, readahead 128 KB, background work on cores 0-1 and system helpers on 0-3 so the rest sleep deeper |
| `performance` | a game from the list is on screen | 7 W sustained / 12 W burst, 40 J burst capacity, zero latency, higher margin, game threads kept "touch" even when idle | see below |
| `fast` | games marked `fast`, or pinned | no power limit | same as performance |

Game-mode kernel tweaks (`performance` and `fast`):

| Tweak | Default | Why |
|---|---|---|
| GPU minimum clock = smallest step >= `GPU_GAME_FLOOR_PCT` of max | 30 % | Stops the Adreno from dropping clocks between frames, which causes frame-time spikes |
| DDR/LLCC/L3 voter `max_freq` = hardware max | on | No software memory ceiling is left in place |
| Optional DDR floor `DDR_GAME_FLOOR_PCT` | off | Helps 1 % lows a little, costs heat |
| top-app `uclamp.min` `TOPAPP_UCLAMP_MIN_GAME`, `latency_sensitive` 1 | 15 | The game never starts from rock-bottom clocks |
| background `uclamp.max` `BG_UCLAMP_MAX_GAME` | 40 | Background apps can't pull clocks up while you play |
| readahead `READAHEAD_GAME` | 512 KB | Faster asset streaming |
| OPlus touch panel `game_switch_enable` = 1 | on | High touch sampling / game touch mode |
| Game heat limit `GAME_HEAT_PLUS` | **0 (off)** | Raises the CPU/GPU passive trip points between 85 and 97 C by up to 5 C, never past 100 C. Critical and hot trips, thermal-engine and ColorOS thermal files are never touched. Goes back to stock at 44 C battery until it cools to 41 C. Off by default: it is the one tweak that trades chip life for frames |

Game mode stays on for 15 s after a game leaves the screen (loading, a popup, the
notification shade), instead of flipping back and forth.

Always on while the module runs (`base`):

| Tweak | Why |
|---|---|
| inotify limits raised | uperf watches the mode file |
| `vm.dirty_*` 10/30 %, 30 s expire/writeback, `vm.stat_interval` 10 | Fewer flush and stat wakeups when idle |
| `vm.page-cluster` 0 | zram swap-in one page at a time (lower latency) |
| `vm.vfs_cache_pressure` 80 | Keeps file metadata cached a bit longer, so apps relaunch faster |
| `kernel.sched_schedstats` 0 | No scheduler stats overhead |
| UFS `add_random` 0, `iostats` 0 | Less per-IO overhead |
| WALT `input_boost_ms` 0, `sched_boost_on_input` 0 | Only with `TAME_KERNEL_BOOST=1` (off by default): one booster instead of two |

## Screen off

* **Powersave**, or **balance** while sound is playing or a call is on
  (`MEDIA_KEEPS_AWAKE=1`). The check is a free look at the kernel's audio streams,
  plus one time-limited look at the audio service every 15 s.
* **Deep sleep**: after `DEEP_SLEEP_MIN` minutes with the screen off (10 by default,
  not while charging), Android's Doze is forced on straight away with
  `cmd deviceidle force-idle deep`, and lifted (`unforce`) the moment the screen turns
  on or the charger goes in. Doze cuts network for most apps, so it waits while sound
  is playing and while the network is moving more than `NET_BUSY_KBPS` (a download,
  an update, streaming). Calls, alarms and high-priority chat messages come through
  regardless.
* **Battery report** on the Status tab: power draw right now, and how much battery the
  last screen-off period (10 min or longer) used per hour, and whether deep sleep had
  to wait.

## uperf config (`config/ace6.json`)

| Change from the generic `sdm8e.json` | Why |
|---|---|
| Power model: 6 perf cores (cpu0-5, about 3.5 GHz) + 2 prime cores (cpu6-7, about 4.3 GHz) | Tells uperf the Oryon layout so it picks efficient clocks first. *Per-core watts are estimates.* |
| cpusets: top-app 0-7, foreground 0-7, background 0-3, system-background 0-5, restricted 0-3 | Close to ColorOS stock. Only plain background apps are kept to four cores |
| Only the game's main thread (UnityMain, GameThread, UE4 main) is held on the prime cores while you touch; render and GPU threads can use any free core | On a 6 + 2 chip, pushing both onto the 2 prime cores made them queue behind each other |
| App main threads are never made real-time and never squeezed onto the prime cores | A busy real-time thread can hold a core for up to 0.95 s per second, which looks like a 1 s freeze while typing |
| ColorOS background services (athena, nhs, deepthinker, logkit, sau…) get background priority and affinity | They stop waking the prime cores |
| `fast` has no WALT `sched_boost` | It pushed every busy thread onto the prime cores and ran them hot |

## Safety

* Nothing runs during early boot: no `post-fs-data.sh`, no `system.prop`, no
  sepolicy rules, nothing mounted. `service.sh` returns at once and waits in the
  background until the phone has booted, is unlocked, and 30 more seconds have passed.
* **Boot-loop guard**: if the phone crashes (kernel panic, watchdog, unknown reason)
  within 2 minutes of the module starting, 2 boots in a row, the next start turns the
  module off in KernelSU and writes `BOOT_GUARD.txt`. Restarts you asked for (power
  menu, adb, an update) are read from `sys.boot.reason` and never count.
* **STOP file**: an empty file named `STOP` in `/sdcard/Android/ace6perf/` or in
  `/data/adb/ace6perf/` stops the module from starting. Delete it to start again.
* Disabling the module reverts everything within seconds. Revert puts every saved
  file back and resets CPU affinity on app processes only (kernel threads and vendor
  daemons were never touched).
* Recovery: KernelSU safe mode (press volume down 3 or more times while the phone
  boots) starts with every module turned off. On temproot, a plain restart already
  leaves all modules off.

## What it does NOT touch (respecting ColorOS)
* Thermal: thermal daemons, `kgsl thermal_pwrlevel` and GPU throttling are left alone.
  The original Game Turbo turned GPU throttling off and killed thermal daemons.
* ORMS, horae, power HAL, perf HAL, Game Assistant: none are stopped (the original
  stopped perf-hal and power-hal). They're only listed in the log.
* OPlus `sched_assist` (UI thread priority) and `cpufreq_bouncing` are left on.
* swappiness, zram and hybridswap stay under ColorOS's control.
* CPU governor: it stays WALT, and uperf only moves the limits.

## Removed from Game Turbo 1.51
* Configs for every other chip (MediaTek, Exynos, Kirin, Tensor, Unisoc, Tegra, other Snapdragons)
* MIUI migt script, MTK `system.prop` and vendor overlays, Scene/vtools hooks
* The bundled A-SOUL module installer and the 2 MB bundled busybox (KernelSU's own is used)
* Thermal and power-HAL killing, and the `chmod 0444` file locking

## Temproot note
If KernelSU is loaded after boot, `service.sh` may not run on its own. Press the
module's **Action** button once after rooting, or just open Clynkx, to start
everything. The scripts are safe to start twice.

Updates need no reboot: the installer makes the new version live during the flash,
stops the old loops and starts the new ones. Clynkx shows the running switcher
version under Settings > Services.

## Known limits
* When uperf stops, revert gives every app thread all 8 cores back. Nice values uperf
  set stay on running apps until they restart or you reboot.
* With AOD on, the backlight may never read 0, so screen-off powersave may not
  trigger. See VERIFY.md.
* Offloaded music (decoded by the audio DSP) is seen by the audio-service check, not
  by the kernel-stream check, so there can be up to 15 s between pressing play with
  the screen off and the switch to normal speed.

## Updates and development

`module.prop` points KernelSU at `update.json` in this repository, so the module card
shows "update available" and installs new versions itself. To publish a version:

1. Bump `version` and `versionCode` in `module.prop`, add a `## vX.Y` entry at the top
   of `CHANGELOG.md`, and commit to `main`. CI runs `tests/run.sh` on every push.
2. On GitHub, open Actions > Release > "Run workflow" (or push a tag `vX.Y`). The
   workflow creates the tag, builds the zip, attaches it to a GitHub release, and
   rewrites `update.json` on `main`.

`tests/run.sh` lints every script, parses the JSON and the WebUI JavaScript, and runs
the helpers, the WebUI backend and a short live run of the switcher against fake
sysfs nodes. It runs on any Linux box with dash and shellcheck. `tests/build.sh`
builds the flashable zip.

## License
Apache License 2.0, see LICENSE and NOTICE.txt. The uperf binary is shipped unmodified
from Uperf Game Turbo 1.51.
