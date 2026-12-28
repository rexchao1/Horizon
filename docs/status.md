# What works, and how we know

Last checked 28 December 2026 on a MacBook Pro (M5 Pro), macOS 27.0.1. No XREAL glasses were connected.
"Live" means `scripts/check-displays.sh`, with real virtual monitors on this Mac.

## Acceptance, in stages

| | Stage | State | Evidence |
| --- | --- | --- | --- |
| 1 | One real virtual monitor: created, captured, removed | **Verified** | Live |
| 2 | Four at once, 1920 × 1200 at 2×; each stream shows its own monitor | **Verified** | Live, by colour |
| 3 | Displays exactly as before after stop, stop during start, quit, `kill`, `kill -9` | **Verified** | Live |
| 4 | Started again in the same process | **Verified** | Live. macOS fault FB17797423 did not appear |
| 5 | Focus, pointer jump, shortcuts, changing resolution while running | **Verified** | Live |
| 6 | Drawing: sharp focus, right places, one-point lines intact | **Verified** offscreen | Render tests, stills viewed |
| 7 | Head tracking maths | **Verified** on about half a minute of recorded motion from another One-series unit, and simulation | Tests |
| 8 | Glasses found, 1920 × 1200 signal, output window | Not tested | Hardware test 1, 4 |
| 9 | Motion from the 1S; monitors stay put | Not tested | Hardware test 2, 4, 6 |
| 10 | Steady mode with the X1's own anchor | Not tested | Hardware test 5 |
| 11 | Unplugging and plugging in, sleep and wake | Logic tested, never live | Hardware test 7 |
| 12 | Glasses buttons, taken and given back | Tested against a simulated 1S only | Hardware test 3, 8 |
| 13 | T3 Code agents | Tested with recorded answers; real sign-in not done | Hardware test 9 |
| 14 | Music, AirPods gestures, voice | Logic tested; never run with permissions | Hardware test 9 |
| 15 | Moving windows to a monitor and back | Not tested; needs Accessibility | Hardware test 6 |

## Measured

Three live runs, four monitors at 1920 × 1200 and 2×, each with a moving test pattern. The tool redraws at up to 120 a second
even when nothing changes; the app does not, so its idle cost should be lower but is not measured.

| | |
| --- | --- |
| Drawing one frame on the GPU | 0.2 to 0.3 ms typical, 3 to 5 ms at the 99th percentile |
| One monitor in view | 56 to 58 pictures a second, 5 to 9% of one core |
| All four moving at once | 53 to 58 a second each at best; single monitors fell to 30 to 44 in some runs. 11 to 14% of one core |
| Nothing moving | 5 to 7% of one core (the tool) |
| Fresh picture on a monitor that was out of view | 59 to 109 ms |
| Start, four monitors | 3.8 to 4.1 s before the start was made parallel; the new start is **not measured yet**. Goal: under 1.0 s |
| Memory, tool with four monitors | about 585 MB |
| Start, four monitors | 3.8 to 4.1 s, of which 1.6 s are fixed waits |
| Memory, tool with four monitors | about 585 MB before captured pictures were drawn without a copy; not measured live since |

Memory at 2×, from an offline stand-in for the live run: a second process owns the surfaces, as macOS does, and never
rewrites one in use. It gave 579 MB for the old code, so it can be trusted to a few megabytes. Now 230 MB:

| | Before | Now |
| --- | --- | --- |
| Our pictures, eight | 390 MB, full size with smaller levels | 101 MB, half size and below |
| Driver's own working memory | 160 MB; 64 MB more once a process mixes render and copy work | 88 MB, render work only |
| Offscreen target | 9 MB | 9 MB |
| Everything else | 20 MB | 32 MB |
| Captured surfaces, charged to macOS and not to Horizon | 16 × 35 MB | the same |

Both live checks print when each part of the start was done. To compare ways of starting without building again, set
`HORIZON_START`, for example `creation=single` or `arrangedQuiet=300`; the names are in `StartReadiness.swift`.
### Fresh pictures on entering the view (simulated, not yet live)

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

Not the copy to the GPU: with four 3840 × 2400 pictures at 60 a second the callback takes 0.2 ms and holds a buffer 4 ms, both at the 99th
percentile (`horizon-probe freshness --feed`, no real capture). Suspected, unproven: a minimum frame interval of exactly 1/60 drops
frames that come slightly early. It is now zero, the display's own rate. WindowServer's load is unmeasured.
`MonitorCapture.Statistics` tells them apart: `shownInterval` long means macOS never made or dropped the frame; only `interval` long
means it came late; `handling` is our own part.

Not measured: head motion to light in the glasses, drift, and long sessions. All need the 1S.

## Guesses to settle on hardware

- The 1S's display name, and whether it offers more than 60 Hz at 1920 × 1200.
- That it sends motion on 169.254.2.1:52998 like the One and One Pro, with the same axes.
- That it answers the settings and button commands proven on the Aura and One Pro.
- That Follow, with the stabilizer off, really leaves the picture alone while Horizon tracks.

## Who owns what

| | Owner |
| --- | --- |
| Wearing the glasses, running [hardware-test.md](hardware-test.md), sending back the results | Rex |
| Permissions: Screen Recording, Accessibility, Automation, Microphone, T3 Code sign-in | Rex |
| Anything published, shared or sold | Rex decides; [ThirdParty/README.md](../ThirdParty/README.md) says what it requires |
| Fixing what the hardware test finds, choosing the default mode, keeping this page true | The Horizon agent |
