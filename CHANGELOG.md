# Changelog

## v2.5.1: updates go live without a reboot

* **Flashing a version makes it live at once.** KernelSU only moves a freshly
  installed module into place during the next boot. On a temproot phone that boot
  never comes with root, so v2.5 flashed over v2.4 kept running the v2.4 scripts
  under a v2.5 label, and "Start services" failed. The installer now copies the new
  files into the live module folder itself, stops the old loops and starts the new
  version. Works the same on permanent root, where the next boot simply finds the
  same files already in place.

## v2.5: one switcher, honest revert, smarter sleep

* **Settings tab fixed.** The backend never returned "Game heat limit", "Deep sleep"
  and "Battery saving when screen is off", so those three rows always said "custom
  value" and the best-settings button never went away.
* **Only one switcher, ever.** Starts from the WebUI, the Action button, the guardian
  and the boot start used to race each other and could leave two switchers running,
  with only one of them stoppable. Starts now take a lock, and any switcher that is
  not the one on record is stopped. A switcher that finds it was replaced steps aside
  by itself.
* **Revert touches app processes only.** It used to reset CPU affinity on every
  thread on the phone, kernel threads and ColorOS-pinned daemons included. uperf
  never changed those.
* **Screen off with sound.** Music, podcasts, voice chat and calls now get normal
  (balance) speed instead of the 0.6 W screen-off budget, and deep sleep waits for
  them (`MEDIA_KEEPS_AWAKE`, new Settings row).
* **Deep sleep waits for a busy network** (`NET_BUSY_KBPS`, 20 KB/s by default), so
  a game update or a stream is not cut after 10 minutes. It is lifted as soon as the
  charger goes in, not only on screen-on. The screen-off report says when it waited.
* **Pinned modes apply while the screen is on.** Screen off is always powersave (or
  balance with sound), so a forgotten "performance" pin no longer keeps the GPU
  floor and heat limit up overnight.
* **Boot guard reads the reboot reason.** Restarts you asked for never count any
  more; only crashes, watchdog resets and unknown reasons do.
* **Game heat limit is off by default** and "Stock" is the recommended choice. It is
  the one tweak that trades chip life for frames, so it is now opt-in. If you had it
  on, your choice is kept; the Settings tab will offer the new best settings.
* **Less work while idle.** The switcher re-reads its settings only when the file
  changes and only rescans the foreground apps when their set changes (opening a
  game always changes it, so detection is still immediate). Idle cost is about one
  process per tick instead of dozens.
* Smaller fixes: the guardian reverts if the module is turned off while the switcher
  is already dead; the uperf watchdog re-pins uperf to the background cores and
  re-applies the current mode after a restart; the game list is replaced in one
  step so the switcher never reads a half-written file; every `dumpsys`/`cmd`/`pm`
  call has a time limit; the STOP file also works from `/data/adb/ace6perf`;
  revert waits for uperf to exit before putting the originals back.
* Updates from KernelSU: `module.prop` now has an `updateJson`, so new versions show
  up on the module card. The repository has CI (`tests/run.sh`) and a release
  workflow that builds the zip and refreshes `update.json`.
* Docs: README describes the current state only (the per-mode table was three
  versions out of date); history lives here; the Apache 2.0 text is shipped.

## v2.4: the switcher no longer stops for hours
* **The bug.** The log showed the switcher going quiet for hours at a time. Each
  time, the next start found it alive but stuck. While it was stuck, nothing
  switched: no game mode, no screen-off saving.
* **Cause.** Every 2 s the switcher read its settings and wrote its log on /sdcard.
  /sdcard is served by an app (MediaProvider). When ColorOS freezes or slows that
  app, any file access there can wait forever.
* **Fix.** The switcher, uperf's mode file, the log and the recorder now all live in
  `/data/adb/ace6perf`, which can't hang like that. The files in
  `/sdcard/Android/ace6perf` are copies, refreshed about every 30 s in the background
  with a 5 s time limit. Edits you make to `games.txt` or `ace6perf.conf` there are
  still picked up.
* **Guardian.** A tiny second loop checks once a minute that the switcher is still
  checking in. If it isn't, the guardian restarts it and logs `guardian: ...`.
* `cmd deviceidle` (deep sleep) calls are time-limited too.

## v2.3: teamfight frame drops and a game recorder
* **Fast mode no longer turns on WALT `sched_boost`.** On this 6 + 2 core chip it
  pushed every busy thread onto the 2 prime cores. In big fights the game's own
  threads then had to queue there, and the prime cores ran hotter.
* **Only the game's main thread is held on the prime cores** while you touch
  (UnityMain, GameThread, UE4 main). Render and GPU threads (UnityGfxDevice,
  RenderThread, RHIThread, GLThread) can now use any free core.
* **Game recorder.** While a game mode is active, the switcher writes one line about
  every 2 s to `game_trace.csv`: CPU and GPU speed, the speed caps, GPU load,
  CPU/GPU/battery temperature and whether the heat limit is raised. When the game
  closes, a one-line summary goes to the log (`game session summary: ...`).

## v2.2: battery saving and a safe game heat limit
* **Daily mode**: system helpers running in the background get a cap too
  (20 points above the "Battery saving in daily use" choice).
* **Screen off**: background work is kept on cores 0-1 and system helpers on
  cores 0-3. uperf's screen-off power budget is 0.6 / 1.2 W (was 0.8 / 1.5 W).
* **Deep sleep**: after 10 minutes with the screen off (not while charging), Doze
  is forced on and lifted when the screen turns on.
* **Battery report** on the Status tab.
* **Game heat limit** (replaces ExtremeGT): only while a game is on screen, the
  CPU/GPU passive trip points between 85 and 97 C are raised by 3 C, never past
  100 C. Back to stock at 44 C battery until it cools to 41 C.
* Installing warns if ExtremeGT is still installed, and Clynkx shows a reminder.

## v2.1: old switcher is replaced after an update
* After updating from v1.9, the old switcher kept running. The switcher now records
  its version; when the installed version differs, starting services stops the old
  switcher and uperf and starts the new ones.
* The uperf watchdog logs whether uperf came back after a restart.

## v2.0: steady game detection
* `pidof` sometimes missed CODM's process. The switcher now finds games among the
  apps in the top-app and foreground groups, then keeps following that same
  process while it stays on screen (importance <= 100).
* The start-up snapshot of CPU max/min clocks no longer writes the value back.

## v1.9: detection and switcher health
* Game detection uses each game's Android importance score (`oom_score_adj`).
* Heartbeat: a switcher alive but silent for 30 s is treated as stopped and replaced.
* Log tab: "Check game detection" writes `detect_check.txt`.

## v1.8: games under a floating window
* Games in the foreground group count too, when their window is visible.

## v1.7: services stay on, start by themselves
* Services started from the KernelSU app move out of the app's process group, so
  ColorOS freezing the app no longer kills them.
* The boot-loop guard counts only real restarts, not presses of "Start services".
* Opening Clynkx starts the services by itself if they aren't running.

## v1.5: fix for the 1-second freezes
* App main threads no longer become real-time (SCHED_FIFO) on touch, and are no
  longer squeezed onto the two prime cores. SurfaceFlinger and the launcher are no
  longer pinned to the prime cores either.
* Game mode stays on for 15 s after a game leaves the screen.
* The phone's own touch boost is back on by default ("Avoid double boosting" = Off).
* If uperf dies, the switcher restarts it (up to 3 times per boot).

## v1.4: boot safety
* Nothing runs during early boot. Boot-loop guard, STOP file, recovery notes.

## v1.2: tuned for Mobile Legends and CODM
* GPU floor 30 % (was 40), game uclamp.min 15 (was 10), background cap while gaming
  40 (was 50). Game list set to Mobile Legends + CODM; games you added are kept.

## v1.1: Clynkx WebUI
* Status, Games, Settings and Log tabs.

## v1.0
* First cut of Uperf Game Turbo 1.51 down to the OnePlus Ace 6.
