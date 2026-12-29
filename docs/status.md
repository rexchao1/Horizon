# What works, and how we know

Last checked 28 December 2026 on a MacBook Pro (M5 Pro), macOS 27.0.1.
"Live" means `scripts/check-displays.sh`, with real virtual monitors on this Mac and the glasses unplugged. "Worn" means someone had the 1S on.

## Acceptance, in stages

| | Stage | State | Evidence |
| --- | --- | --- | --- |
| 1 | One real virtual monitor: created, captured, removed | **Verified** | Live |
| 2 | Four at once, 1920 × 1200 at 2×; each stream shows its own monitor | **Verified** | Live, by colour |
| 3 | Displays exactly as before after stop, stop during start, quit, `kill`, `kill -9` | **Verified** | Live |
| 4 | Started again in the same process | **Verified** | Live |
| 5 | Focus, pointer jump, shortcuts, changing resolution while running | **Verified** | Live |
| 6 | Drawing: sharp focus, right places, one-point lines intact | **Verified** offscreen | Render tests, stills viewed |
| 7 | Head tracking maths | **Verified** on about half a minute of recorded motion from another One-series unit, and simulation | Tests |
| 8 | Glasses found, 1920 × 1200 signal, output window | **Verified** | Worn |
| 9 | Motion from the 1S; monitors stay put | Shake with a still head 0.2 to 0.3 pixels, was 0.8; head to picture 5 to 6 ms, was 33. **Measured on the 1S with a replayed head; not yet worn since.** Worn before that: no arcs, but small fast shakes. Quicker prediction filters since, on the 1S with a still Mac: turning 1.2 to 2.1 pixels, 8% late; with something moving on the Mac's own screen 2.5 pixels, 22% late | `scripts/eval.sh`; decisions.md 1 |
| 9' | No slices in turns | **Measured on the 1S** with a replayed head, 28 December: seams in 0% of moving pictures, were 41 to 55%; shake in turns 0.6 to 1.3 pixels, was 1.4 to 2.5. By macOS's own times. **Worn**, 29 December, three monitors: "like 0 lag or shaking". 20 to 76% still come a refresh later than meant, in the right place | `PlacedTests`, `horizon-probe slices`, `text --placed`, `hand-over check`; decisions.md 1 |
| 9a | Adding, removing, resizing, other text size, ultrawide monitor, other layout while running | **Live on simulated glasses** without blinks or jumps. What `look=1` still reports was looked at: another app's black pill at the top of new monitors, and the simulated head's first quick step | `scripts/eval.sh` with `look=1` |
| 9a' | A monitor macOS turns on late, the glasses parked without monitors, apps behind the picture | **Failed live**, 29 December, and that is in macOS's log: decisions.md 4. The new rules are tested; the session's part **never run** | `SessionRulesTests`; hardware test 11 |
| 9b | Fades, pause, looking away, low heat, starting with the lid closed | **Live on simulated glasses**, 28 December: fades, pause, glance, looking away, low heat, unplugged and back, Anchor, stop. Lid closed: never live | `look=1`, `look=2`; `FilmTests`, `LookAwayTests`, `WatchTests` |
| 9c | The pointer's way follows a layout change; opening the lid; glasses that come back mirrored; ending when macOS's display service hangs | Rules tested, the session's part **never run** | `SessionRulesTests`, `WatchTests` |
| 10 | Held by the X1's own anchor: one monitor, or two in Ultrawide | Drawing tested; **not tested on the glasses** | Tests; hardware test 5 |
| 11 | Unplugging and plugging in, sleep and wake | **Live on simulated glasses**: all monitors keep their size and show themselves, also when one is removed and added, or Horizon started again, after that. On the 1S and sleep: never | `look=3`; decisions.md 4 |
| 12 | Glasses buttons | Reading them **verified** on the 1S. Taking and giving back tested against a simulated 1S only | Hardware test 8 |
| 12a | The glasses' settings: read, set, borrow, put back after stop, lost connection and `kill -9`; without a session too | Tested against a simulated 1S. On the 1S only reading, and writing the switch-off time. **Screen size and distance never seen on a 1S** | `scripts/test.sh`; `horizon-probe settings` |
| 12a' | One turner only: Follow and full size while Horizon tracks, put back after | Worn 29 December without it: monitors tilted against a rolled head and ended at a black border. Horizon's own part **verified** offscreen, from raw readings to pixels, to 0.05° held and 0.45° rolling at up to 80°/s. The wearer believes the glasses were in Anchor; the switch, Ultrawide on and off, Side View, refusals and drops are tested against a simulated 1S only, **never on the 1S** | `LevelTests`, `WatchTests`, `SettingsTests`; decisions.md 4a |
| 12b | Sound outputs: list, switch, volume | **Verified** with the 1S as USB sound and the Mac's speakers. Bluetooth not tried | `horizon-probe sound --try` |
| 12c | ⌃⌥Escape when Horizon hangs; ended by force after 2 s, or 7 s for a stop that hangs | **Verified** with the real guardian and a stand-in for Horizon: hanging, slow, dying, guardian killed. macOS grants the shortcut without a permission. **Never live**: a real key press, in Mission Control, and the displays afterwards (`kill -9` alone is verified, row 3) | `EscapeTests`; hardware test 10 |
| 12d | Horizon's log (`horizon-probe events`), "Something went wrong" (⌃⌥W) | Size, rights, two writers, stalls tested. What a real session writes: **never seen** | `EventLogTests`; hardware test 10 |
| 12e | Random use, many things at once (`docs/robot.md`) | Thousands of random runs on stand-ins for macOS, the glasses and time; 29 December. What it found and was put right is **tested there only**: arrangements macOS overrides late, refused changes, late and mirrored monitors, the wearer's mode and screen size, the pointer behind the picture. **Never live**: `scripts/robot-live.sh` | `RobotTests`, `scripts/robot.sh` |
| 13 | T3 Code agents | Tested with recorded answers; real sign-in not done | Hardware test 9 |
| 14 | Music, AirPods gestures, voice | Logic tested; never run with permissions | Hardware test 9 |
| 15 | Moving windows to a monitor and back | Not tested; needs Accessibility | Hardware test 6 |
| 16 | Text enhancement (⌃⌥E) | New filter, measured offscreen, light and dark. Not yet judged in the glasses | `horizon-probe text --out DIR` |
| 17 | Interface: layouts, map, glasses controls | Every state drawn and viewed; layouts, snapping, making room, old files and undo tested. With real mouse and key events, glasses idle, 28 December, **before** the window's lower bar was rebuilt: layout tiles, adding, removing, dragging, snapping, corners, Size, text size and undo. **Not run yet**: the new lower bar, glasses controls, sound, Settings, the smallest window, Tab | `--render-ui`; tests; `scripts/check-ui.sh` |
| 17a | Curve and Transparency | Drawing **verified** offscreen: bent pictures against the geometry, also row by row; flat pictures the same to the byte; no overlaps in any built-in layout, also with one monitor enlarged; kept, undone, old files. **Live on simulated glasses**, 28 December: both sliders, undo, with one curve for all. **Curve per monitor**: equal curves hang exactly as before, mixed ones do not cover each other, the old setting moves over; tests and drawings only, **never live**. In the glasses: never | `CurveTests`, `RenderTests`, `PanelTests`; `horizon-probe text --curved`, `render`; written but not run: `check-ui.sh` part `curves` |
| 17b | Quick bar on the monitor (⌃⌥B) | Its views drawn and viewed. **Live on simulated glasses**, 28 December: button, shortcut, Escape, curve and height, closes by itself, app in front stays in front. The row 1 2 3 4 All and Tidy up came later: **never live**. In the glasses, VoiceOver: never | `--render-ui`; `look=1`, `check-ui.sh` parts `bend` and `bar`, changed since they last ran |
| 17c | Menu bar panel with the map | Every state drawn and viewed. **Never live**: clicks and drags in it, the light on the chosen monitor, ⌘Z there, and above all whether it stays open during a drag and when a display is added or removed | `--render-ui`; `PanelTests`; written but not run: `check-ui.sh` parts `menubar` and `menu` |
| 17d | Tidy up (⌘T) | Chooses the nearest neat arrangement since 28 December. 36 messes drawn before and after and looked at; 600 random layouts and 840 disturbed built-in ones: never covers, twice is the same as once, nobody changes sides, built-in layouts stay and come back; also with leaning monitors. A few sets too large to hang neatly are left alone. **Never live, never worn** | `TidyTests`, `TidySheet`, `LeanTests`; written but not run: `check-ui.sh` part `tidy` |
| 17e | Lean for each monitor | Drawing **verified** offscreen: pictures against the geometry, row by row, also bent; at 0° the same to the byte as before it existed (19 stills compared). Footprint, gaps, looking away, focus, undo, old files tested; map, menu, window and quick bar drawn and viewed. Dragging a leaning monitor's corner: **never tried**, as all else live or in the glasses | `LeanTests`, `RenderTests`, `PanelTests`; `horizon-probe render`, `text --leaning`; written but not run: `check-ui.sh` part `curves` |
| 18 | Rows drawn for their own time (`ScanOut`), against the warp in the bottom corners | Drawing **verified** offscreen. On by default, a guess: whether the 1S lights row by row is **not known** | Render tests; `horizon-probe text --scan` |
| 19 | Softer white pages, large text as the default | Drawing **verified** offscreen. Opening at 1920 and switching to 1440 points **verified** live | Render tests; `scripts/check-displays.sh` |

## Measured

One live run of the tool with four monitors at 1920 × 1200 and 2×, two cycles, a moving test pattern on each, then three starts of
the app. The tool redraws at up to 120 a second even when nothing changes; the app does not.

| | Result | Goal |
| --- | --- | --- |
| Memory, tool with four monitors | 236 to 245 MB, was about 585 | Half: **met** |
| Start, app: first monitor, without glasses | 0.89 to 1.11 s | Under 1.0 s: about met |
| Start, app: first monitor, simulated glasses; all four | 1.6 s; 3.7 to 4.1 s | Under 1.0 s: **not met** |
| Start, one monitor, tool | 0.39 s | |
| One monitor in view | 58 to 59 pictures a second | 55: **met** |
| All four moving at once | Five of eight readings 58 to 59 or 54; the others 30, 37 and 39 | 55 each: **not met** |
| Fresh picture on a monitor that was out of view | 70 and 91 ms | |
| Drawing one frame on the GPU, without text enhancement | 0.3 to 0.5 ms typical, up to 5.6 ms at the 99th percentile | |
| CPU, tool | 10 to 19% of one core all moving, 6 to 12% one in view, 4 to 5% still | |
| App, resident memory and CPU | 150 MB, 1.7% | |

Where the start goes: creating the monitors 1.2 to 1.6 s, arranging them about 0.5 s, checking that it holds 0.1 to 0.25 s; streams and first
pictures overlap with that. Created in parallel, the four finish roughly 250 ms after one another, so macOS appears to set them up in turn.

Text enhancement, offscreen, 11 to 14 pt at the standard size, under the recorded head; 100% is a real monitor in the same place:

| | Sharpness | Weight of the letters | Error | Halo | Flicker in motion |
| --- | --- | --- | --- | --- | --- |
| Light on dark, 2×: before, now | 104, 93% | 107, 104% | 3.2, 2.3% | 5.7, 1.4% | 4.05, 2.90% |
| Dark on light, 2× | 94, 89% | 85, 101% | 2.3, 1.6% | 3.5, 0% | 3.20, 2.55% |
| Light on dark, 1× | 95, 91% | 115, 105% | 5.1, 3.3% | 2.1, 1.6% | 2.87, 2.82% |
| Dark on light, 1× | 85, 87% | 84, 97% | 3.6, 2.5% | 2.7, 1.8% | 2.54, 2.37% |

Two monitors in view at 120 pictures a second: 1.13 ms of GPU time, before 1.56. The 99th percentile was 1.2 on a quiet Mac, before 2.6;
with other work on the Mac it ran from 1.5 to 4.8, and from 2.1 to 4.2 for the plain picture. Under 3 is therefore **not proven** on a busy Mac. A monitor's edge flickers by 0.5% of white, before 1.0.

Less GPU work, 28 December, **offscreen only** (`horizon-probe work`, recorded head, 2×, 120 pictures a second, "changing" is 60 new pictures a second on every monitor of the layout). Two runs
each, on a Mac in use. Drawn pictures are the same to the byte, on time and late; `text`, `slices` and `steadiness` print the same as before:

| | GPU time a second, before | Now | One picture at full speed, before | Now |
| --- | --- | --- | --- | --- |
| One monitor: still; changing | 162 to 173; 176 to 184 ms | 161 to 167; 144 to 156 ms | 0.26 ms | 0.25 ms |
| Three, two in view | 174 to 184; 221 to 256 | 165 to 170; 144 to 149 | 0.29 | 0.26 |
| Four in view | 180; 265 to 287 | 139 to 168; 151 to 153 | 0.29 | 0.24 |
| Each captured picture | | | 0.27 | 0 |

GPU energy with four changing: about 0.60 W, now 0.41, over the Mac at rest. Memory of the measuring tool 572 MB, now 496. 

**Live on the 1S**, 29 December (`scripts/load.sh`, one run, replayed head, four monitors), GPU energy of the whole Mac: 0.09 W without Horizon, 0.39 still, 0.55 scrolling.
GPU time: Horizon 17 to 18%, WindowServer 10 to 13% (4.8% without). Three monitors after the GPU savings: seams 0%, shake in turns 0.6 to 1.0 pixels, still 0.31;
19 to 36% of pictures late over these runs. **Never run live**: the `menu`, `tidy`, `curves` and `bar` parts of `scripts/check-ui.sh`, so the menu, Tidy up, Lean and curve per monitor;
The owner chose to use the app instead (29 December).

Lean, offscreen, small light text at 2×, ordinary monitor, someone turned to the far edge (`horizon-probe text --leaning`). x is how high a 13 point x of large text looks; 9′ is the least:

| Lean | Middle: sharpness, x | Far edge: sharpness, error, flicker, x |
| --- | --- | --- |
| 0° | 93%, 12.3′ | 92%, 2.7%, 2.97%, 11.9′ |
| 10° | 93%, 12.1′ | 88%, 3.5%, 3.07%, 11.0′ |
| 20°, the end of the slider | 91%, 11.5′ | 83%, 4.6%, 3.17%, 9.9′ |
| 30°, not offered | 89%, 10.6′ | 78%, 6.0%, 3.24%, 8.7′ |

Forward is the same with the lower edge, to a percent. The near edge gets sharper (96%). At "Medium text" and 20° the x at the far edge is 8.5′, under the least.

Curve, offscreen, small light text at 2×, someone turned to the monitor's right edge (`horizon-probe text --curved`). The middle is the same at every curve
(sharpness 93%, error 2.3%, flicker 2.90%). Letters are against those in the middle, flicker is in a slow pan:

| | Letters wide | Sharpness | Error | Flicker | Flicker of level lines |
| --- | --- | --- | --- | --- | --- |
| Ordinary monitor: flat, half, full | 92, 97, 100% | 89, 92, 93% | 3.3, 2.7, 2.3% | 3.07, 2.98, 2.91% | 2.54, 2.44, 2.35% |
| Ultrawide: flat, half, full | 69, 87, 100% | 71, 85, 94% | 7.0, 4.1, 2.2% | 3.25, 3.06, 2.79% | 2.73, 2.67, 2.35% |

GPU time for two monitors: 1.17 ms flat, 1.18 bent. The gap between neighbours in Three goes from 2.9° to 1.0°, equally wide from top to bottom.

Memory at 2×, from an offline stand-in for the live run: a second process owns the surfaces, as macOS does, and never
rewrites one in use. It gave 579 MB for the old code, so it can be trusted to a few megabytes. Now 230 MB:

| | Before | Now |
| --- | --- | --- |
| Our pictures, eight | 390 MB, full size with smaller levels | 101 MB, half size and below; since then only for monitors drawn from them |
| Driver's own working memory | 160 MB; 64 MB more once a process mixes render and copy work | 88 MB, render work only |
| Offscreen target | 9 MB | 9 MB |
| Everything else | 20 MB | 32 MB |
| Captured surfaces, charged to macOS and not to Horizon | 16 × 35 MB | the same |

Both live checks print when each part of the start was done. To compare ways of starting without building again, set
`HORIZON_START`, for example `creation=single` or `arrangedQuiet=300`; the names are in `StartReadiness.swift`.

### Fresh pictures on entering the view (simulated; only the raise from hidden is measured live)

`horizon-probe freshness` runs scripted head motions through the real tracker, scene and policy, and assumes a stream takes the
measured 59 or 109 ms to speed up. Time a monitor is in view before its stream is at full rate, worst case at 109 ms:

| | Position only, every 50 ms | Forecast, every 8 ms |
| --- | --- | --- |
| Slow pan, calm glance (110°/s) | 171 ms | 0 |
| Fast glance from rest (294°/s) | 158 ms | 70 ms |
| Looking around for 20 s, mean | 130 ms | 12 ms |

The fast glance from rest cannot reach zero this way: a direct neighbour is 2.3° to 2.5° outside the view, reached about 60 ms after the
head starts. `standby: 0.06` in `SpatialScene.visibility` does reach it, by keeping three neighbours at full rate with a still head. Off.

### Slow single monitors: what is known

Not our handling: about 1 ms a picture live. In the slow monitors the frames are stamped 33 ms apart by macOS itself, so every second one was
never made or was dropped before Horizon. A minimum frame interval of zero instead of 1/60 did not cure it. Which monitor is slow
changes between cycles. Still open: WindowServer's load, or the test windows not drawing at 60.
`MonitorCapture.Statistics` tells them apart: `shownInterval` long means macOS never made or dropped the frame; only `interval` long
means it came late; `handling` is our own part.

Not measured: head motion to light in the glasses, drift, and long sessions. All need the 1S.

## The 1S, as found (firmware 1.8.1)

- Display name "XREAL 1S"; 1920 × 1200 at 60, 90 and 120 Hz. USB 3318:043E.
- Motion on 169.254.2.1:52998, about 1017 samples a second. Axes: right +X, up −Y, back −Z. Drivers for the One give inverted pitch.
- Factory calibration of this pair: view 42.2 × 27.3°, 49.05° diagonal; sensor turned 0.6° down against the picture; gyro scale within 0.5%.
- Buttons arrive as message 10030 even without taking them: 1 bottom, 2 rocker front, 3 rocker back, 4 top; state 1 down, 2 up.
- Chip temperature (10121) is a 32-bit float, 46 °C. A value of 0 comes as an empty answer.
- Firmware (10013), 3D (10273), ultrawide (10277) and 10404 answer. 10404 was taken for Anchor and is not. The mode (10421) answered `1a 00` when asked with
  `1a 00`; since 29 December it is asked with `18 00`, as two projects do on a One and One Pro. **Not yet tried on the 1S**: `horizon-probe settings` shows `spaceMode`, 0 Anchor, 1 Follow.

Still a guess: that Horizon can take the buttons and give them back on the 1S.

## Who owns what

| | Owner |
| --- | --- |
| Wearing the glasses, running [hardware-test.md](hardware-test.md), sending back the results | The owner |
| Permissions: Screen Recording, Accessibility, Automation, Microphone, T3 Code sign-in | The owner |
| Anything published, shared or sold | The owner decides; [ThirdParty/README.md](../ThirdParty/README.md) says what it requires |
| Fixing what the hardware test finds, choosing the default mode, keeping this page true | The Horizon agent |
