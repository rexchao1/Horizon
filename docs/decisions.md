# Decisions

## 1. Horizon tracks the head; the X1 chip is the second mode

The X1 in the 1S holds a picture still by itself, and better than a computer can, since it corrects just before the
panel. The plan was to use it wherever possible. Two facts limit it:

- It holds **one** picture: whatever arrives over the cable. That is 1920 × 1200, or 3840 × 1080 in ultrawide, about two monitors.
- No known interface gives its fused head position to the Mac. The glasses send raw gyroscope and accelerometer readings instead, about 1000 a second.

Four separately placed 1920 × 1200 monitors do not fit in one picture. So there are two modes. Horizon chooses; the wearer is never asked who holds the picture:

- **Monitors around you** (default). Horizon fuses the motion readings and draws all four. Glasses in Follow, stabilizer off, or both would move the picture.
  Horizon puts them in Follow itself while it tracks, and back afterwards: section 4a.
- **Held by the glasses.** Glasses in Anchor. Horizon sends one full-size monitor untouched and the X1 holds it. Also the fallback when the glasses send no motion.
  With **Ultrawide** on in the glasses' menu Horizon sends two monitors side by side in the 3840 × 1080 picture, each at 90%, and the X1 holds both.
  Horizon follows the glasses into it by itself, because the 3840 mode is offered only then. A shortcut or the pointer brings in the other two.
  Horizon notices both by itself (`Session.followMotion`), and changes over behind a short black. There is nothing to choose: `mode` is internal.
  Drawing more than what fits by moving that picture with the head would bring back Horizon's own delay, so it is not done.

The custom tracking still has to earn its place against the X1: step 5 of the hardware test. If "around you" is visibly
worse, make "steady" the default. The tracking knows rotation only: leaning does not move the monitors.

What keeps monitors still, each found missing on the glasses once:

- **The factory calibration**, read from the glasses at every start (10015, read only): how the sensor sits against the picture, the true
  field of view, gyro and accelerometer corrections. Never derive the sensor's tilt from how the wearer holds their head: 7° of error makes
  monitors swing in arcs. Never use the advertised 52°: the 1S shows 49°, and monitors then follow the head by 7% of every turn. The answer
  also holds the serial number, so it is never printed or stored.
- **Prediction to the light, not to the frame** (`HeadPredictor`, from Pocket XR), with sample times from the glasses' own clock. The last part, the
  look-ahead after macOS calls a frame shown, cannot be measured without a camera. 12 ms is an estimate; ⌃⌥− and ⌃⌥= change it live.
- **The picture handed to the screen directly, just before it is due.** `SurfaceView.runDirect` draws on its own thread with display sync off, timed by a
  `CADisplayLink`, and learns both how early it must start (3 ms at least) and when pictures really appear. Measured on the 1S with nobody wearing it, by
  replaying the motion of a wearer's head (`scripts/eval.sh --uses-my-displays real`):

  | | Head to picture | Shake, still head | In turns | Off from the right place |
  | --- | --- | --- | --- | --- |
  | Queued by macOS, as before | 33 ms | 0.8 pixels | 3.0 to 5.5 | 8 to 10 |
  | Direct | 5 to 6 ms | 0.2 to 0.3 (once 0.5) | 1.1 to 3.7 | 0.5 to 1.9 |

  4 to 10% of pictures still come one refresh late; that time is lost in macOS's hand-over, not on the GPU. Tried and worse or no better: display sync on
  (queue grows to 25 to 40 ms), a queue held back to 0 or 1 (12.5 to 13.7 ms, alternating, shake 0.6 to 1.2), a private GPU priority (no difference), fixed margins of
  4 to 7 ms (as good as the learned one). A picture may tear near the top or bottom edge; nobody has looked yet. `HORIZON_OUTPUT=queued` is the old way.
  **Not yet tried on the glasses**, each off by default (`Pacing`):

  | | What it does | Why |
  | --- | --- | --- |
  | `HORIZON_DIRECT=1` | View says it is opaque, layer in the screen's own colours | Late pictures do not come in whole refreshes: 3.5 to 5 ms pass between GPU and screen, up to 11 at p95. That looks like macOS drawing the screen itself. AppKit does paint a black background behind our picture, which kept other apps from going straight to the screen |
  | `HORIZON_DIRECT=sync` | The same with display sync, and one refresh left out after a late picture | Straight to the screen without sync tears. Only worth a run if the first says "straight to the screen" |
  | `HORIZON_WARM=1` | 0.4 ms of GPU work nobody sees, 1.5 ms before each picture | A frame took 1 to 2 ms on the GPU in the session, 0.3 to 0.5 unpaced: it slows down in between |
  | `HORIZON_REALTIME=1` | Real-time thread, `mach_wait_until` | `Thread.sleep` wakes 0.9 to 2 ms late, a real-time thread 0.01 to 0.02 |
  | `HORIZON_TIMED=1` | `present(at:)` the refresh | Would allow an early start without tearing, if macOS heeds it with sync off |

  **Compared on the 1S, 28 December, 20 s each, none reaches 1%.** Late in the first and second 10 s, one monitor, still screens: as always 7.9 and 8.5%, DIRECT 8.4 and 7.0,
  WARM 6.0 and 4.6, REALTIME 9.0 and 10.8, WARM with REALTIME 6.0 and 5.6. TIMED: 100%, 24 to 28 ms. Not tried in the app: `DIRECT=sync`.
  - **macOS never passes the picture straight on while Horizon records**: the recording dot (`StatusIndicator`, above the shielding level) lies on every display.
    It is a privacy sign: do not hide it without the owner's word. It is also not the cause: in a bare test window that did go straight, 8 to 16% came late,
    and with display sync every picture came 2 refreshes after its own (3 while recording).
  - **What makes pictures late is other work of WindowServer, above all on the Mac's own screen.** Bare window: 8 to 17% late with a still screen, 78 to 88%
    with a moving 1000 x 600 window there, 46% with that screen at 60 Hz. In the app: monitors scrolling 10 to 15%, something moving on the Mac's screen
    22% as always and 29% with WARM and REALTIME. So judge with `busy=1` and with motion on the Mac's screen; a still Mac flatters.

  **The slices the wearer saw are most likely tearing, and lateness is not the main cause.** Not proven: nobody has compared closely yet. A picture that
  appears 2 ms after its refresh counts as on time above, but the top quarter of the glasses still shows the one before. `horizon-probe slices RECORDING` judges five rows
  apart. Simulated on the worn recording, 12 ms in the glasses; how pictures scatter around the refresh is made up to match what was measured:

  | | Shake, still head | In turns | Seams of over 1 pixel, share of refreshes in turns |
  | --- | --- | --- | --- |
  | As now, 8% late | 0.41 pixels | 5.0 | 68%, middle step 11.8 pixels |
  | As now, none late | 0.37 | 4.4 | 67%, 11.6 pixels |
  | Whole pictures, read 1.5 refreshes ahead | 0.43 | 2.0 | none |
  | Whole, 2 refreshes; the same with 10% late | 0.54; 0.59 | 2.7; 4.7 | none |
  | Whole, 3 refreshes | 0.79 | 4.3 | none |
  | Placed by macOS (below), 1.9% shown a refresh late, as measured with something moving on the Mac's screen | 0.40 | 2.5 | none |
  | The same, all on time; 7.2% late, as measured with a still Mac | 0.39; 0.43 | 2.0; 3.6 | none |

  So fewer late pictures cannot cure the slices; only output without tearing can. The row correction cannot make slices: it changes evenly from row to row.

  **`PlacedOutput` is what the app uses**; `HORIZON_OUTPUT=direct` is the one before. Metal draws the view with 96 pixels more on each side, and Core Animation gets it in one
  transaction with where it belongs at each of the next refreshes (`PicturePath`). macOS shows it whole, at a refresh, as drawn. If no newer one came in time it moves the old one on.
  - Measured on the glasses on 28 December with plain layers, sent 2 ms before a refresh: they appear 9.9 ms later (4 ms before: 11.9), placed for that moment to 0.5 ms. Placed for the
    refresh before: 1.9% with something moving on the Mac's screen, 7.2% with a still Mac. Not known whether those were seen late or only stamped late by the recorder, nor why
    a still Mac is worse; perhaps its GPU slows down. `horizon-probe hand-over` compares both with what Metal says. 
  - **`PlacedOutput` on the 1S, 28 December**, replayed head, one monitor, ranges over two times 10 s. Read back, 0 of 1569 pictures were in a wrong place, with 1 to 11% late,
    so the eval judges a late picture by the refresh that shows it.

    | | Seams in moving pictures | Shake in turns | Still | Head to picture |
    | --- | --- | --- | --- | --- |
    | Placed, monitor scrolling | 0% | 0.7 to 1.3 | 0.29 to 0.32 | 12.6, for a while 20.3 ms |
    | Direct, monitor scrolling | 41 to 45% | 1.4 to 2.5, seams not counted | 0.17 to 0.22 | 4.8 to 5.7 ms |
    | Placed, still | 0% | 0.6 to 1.2 | 0.26 to 0.29 | 12.5 ms |
    | Direct, still | 50 to 55% | 1.5 to 1.9, seams not counted | 0.25 to 0.27 | 5.5 ms |

    Still open: 20 to 76% of pictures come one refresh later than meant. Begun 3 ms before a refresh nearly all do while a monitor scrolls, at 6 ms again more than at 4.5.
    In the probe a still Mac is worse (11 to 32%) than a busy one (0.2 to 1.3%).
  - A `CAMetalLayer` with `presentsWithTransaction`, not surfaces of our own: Core Animation alone knows when one is free again, and writing too early froze the Mac.
  - One place for each refresh, changing halfway between two. On time Core Animation changes no byte (`PlacedTests`), so text is as sharp as before. One refresh late it is filtered
    once more: sharpness 77% instead of 93, for that refresh.
  - The margin: one refresh late the picture moves by 38 pixels at most in the worn recording, two 81, three 119 (99.9th percentile 31, 67, 98). It never moves by more than the margin, so its
    edge stays out of view; in faster turns the monitors then lag instead. Only the part a picture's own path can bring into view is drawn (`PicturePath.seen`), the rest
    stays black: on the worn recording 104% of the view instead of 128%. The drawable keeps its size.
  - Two refreshes at full pace, then slower, at rest after five: a stalled hand-over must not let the picture run away.
  - `ScanOut` stays in Metal, for the refresh the picture is meant for. Moved on, a picture keeps that lean, which is right as long as the pace is about the same.
  - The prediction's filters were tried again for this delay (1 to 4 ms for the rate, 1.5 to 10 for its change): none better by more than 3%, so they stay.
  - The note moves with the picture when that is late, by the same few pixels.

  Dead: **writing into a surface already handed over**, see the freeze below. Untried: plain display sync. **The X1 holds it** (step 5 of the hardware test) needs none of this, but only for one
  monitor, or two in Ultrawide.

  `scripts/eval.sh` prints the share of late pictures, whether they come in runs, and whether macOS passes the picture straight to the screen.
  The way to less shake is less delay, the same for every frame. In simulation (made-up tremor, the sensor's real noise) holding or smoothing the pose of a
  still head did not reduce the shake (1.65 to 1.75 pixels against 1.3) and doubled the error in turns. The sensor's own noise is 0.1 pixels. Real recordings
  (`HORIZON_RECORD_MOTION`) should decide any further filter.
- **Never let the GPU write into a surface that is on a screen or queued for one.** Done on the glasses on 28 December (a part of `horizon-probe hand-over` that is gone): both displays stuck about 3 s in, and macOS restarted WindowServer, ending every open app. The GPU report says "blocked by IOFence": writers
  waiting for a surface whose reader never let go. Do not bring it back, also not with the CPU copying. While recording it would not help anyway, because macOS then shows its own copy.

- **Gravity averaged over 3 s in the world**, so the head's own accelerations do not tilt the room.

**Judge any change to this with `horizon-probe steadiness RECORDING`, not by asking someone to wear the glasses.** On the one public recording of real
motion (one-xr, 28 s, an XREAL One, unknown whether worn), if the glasses add 8 ms, turning shakes by 0.9 to 1.0 pixels with the right look-ahead and
2.4 when it is 4 ms off: the look-ahead is the value that matters most, and 12 ms is still a guess. Pocket XR's whole chain, with its still lock and
smoothing, came out at 11 to 19 pixels in turns and 5 near still on the same recording, which is why those two stages are not here.

On our own recording (151 s worn, 17.5 ms from reading the head to light; chosen on the first half, checked on the second), simulated:

| | Shake in turns, first / second half | Still head |
| --- | --- | --- |
| Rate and acceleration filters of 3 and 10 ms, as before | 1.08 / 0.74 pixels | 0.26 / 0.19 |
| 1.5 and 3 ms, now | 0.90 / 0.53 | 0.27 / 0.16 |
| Now, and 4% of pictures one refresh late | 2.90 / 2.58 | 0.32 / 0.23 |
| Now, and 10% late | 4.44 / 3.95 | 0.38 / 0.30 |

So **late pictures, not prediction, make nearly all of the shake in turns** (about nine tenths of its square at 4%), and no filter can take it away: under
1 pixel needs well under 1% late. A look-ahead that is 4 ms wrong gives about 2 pixels with either pair of filters.
Tried on the same recording and no better: a least-squares fit over the last 12 to 84 ms of motion, and the ways of Monado `94c0001` (constant rate, averaged rate, One Euro on the
rate), Breezy Desktop `5775d63` (constant rate from two poses) and ILLIXR `153fc6b` (Runge-Kutta over the last two rates). None of these three uses
acceleration, which costs them 1.07 to 1.56 pixels in the second half. No code was taken.

Recentring moves the layout, never the sensor's calibration. After Start the monitors stay in front of the head until it rests, because Start
is pressed while looking down at the Mac.

### GPU work

Judge with `horizon-probe work` offscreen and `scripts/load.sh` live. A picture takes 0.23 to 0.26 ms at the GPU's full speed and about 1 ms at 120 a second, because
the GPU slows down when it has little to do: compare only times taken at the same pace.

- **Smaller levels of a monitor's picture are made only when it is drawn from them** (more than 3 of its pixels to one of the glasses', or text enhancement off). Made for every captured
  picture they cost 0.27 ms each, as much as drawing the whole view, and nobody read them.
- **Tried and dropped**: half-precision filtering, 0 to 5%. A map of evenly coloured 8 × 8 squares, so that empty parts of a page need one sample instead of 16: exact, 15% less for a still
  editor page, but 7% more for dense text and 0.13 ms for each captured picture, so with monitors changing it costs more than it saves.
- **Not done, because it could be seen**: leaving out pictures when the head moved less than half a pixel (17% of refreshes; today's sixth of a pixel leaves out 2%), which adds steps to a still
  head's 0.3 pixels of shake; letting Core Animation move the last picture instead, which filters text twice (sharpness 77% instead of 93).
- What is left is the filter, about 0.1 of the 0.25 ms, and colouring and storing 2.3 million pixels. Less of either means softer text.

## 2. Parts of Pocket XR on our own core, not a fork

| | Pocket XR for Mac | AR Workspace Manager | RealWarp |
| --- | --- | --- | --- |
| Licence | GPL-3.0 | PolyForm Noncommercial | Closed, paid |
| Used | Control protocol, USB ids, display workarounds, motion prediction | Lessons only | Nothing |
| Why not as a whole | Assumes 16:9; captures monitors nobody looks at at full rate; phone streaming host on by default | Licence cannot be combined with GPL; assumes 16:9; no tests | No source |

At 16:10, the 16:9 assumption puts the world lock off by about 7% and 27% respectively.
Horizon is therefore GPL-3.0. It may be sold, with source. To close it, every file that says it is adapted must be replaced.

## 3. One capture stream per monitor

Four streams, not one wide canvas, because each monitor keeps its own resolution and its own rate: 60 a second in view,
10 just outside it, 1 behind you. A monitor the head is about to reach counts as in view: the gyroscope's speed and its change
say where the head will be 160 ms on, longer than a stream takes to speed up. It slows down again after 3 s. Each stream is limited to one Horizon display, so nothing on the Mac's own screen is captured.

## 3a. Nothing blinks or jumps

macOS shows every step of a change: a new monitor is black until its desktop is drawn, a new resolution comes after some wrong pictures, and
while displays are rearranged every picture on the Mac may stop for a few hundred milliseconds. So what the wearer sees is kept apart from what macOS does:

- `SpatialScene` gives each monitor its own way through time: it fades in with its first real picture, fades out when removed, slides to a new place
  (fades there when that is more than 60° away) and dissolves from one picture into the next. A new shape is taken up only with its first picture.
- `PictureDesk` stands between streams and compositor and keeps back what is not real yet: wrong size, black, or arrived during a rearrangement.
- `SceneState.setDark` is the only way to black, and counts reasons: closed, paused, away, stopping, changing. Whatever cannot be shown calmly
  (another refresh rate, another way of drawing, a calibration) happens in `Session.veiled`.
- Displays are not changed while something is moving in the picture (`matchMonitors`).
- The glasses' window opens, black, before anything is changed, and closes after everything but the displays has been put back.

Judge it with `scripts/eval.sh ... look=1` and `look=2`, which film the simulated glasses. Steps that move the picture as a whole are judged by the
pace of change (`BlinkFinder(moving:)`), because there every place in the picture comes and goes.

Looking at the Mac (`LookAway`) is decided from pitch, which is true to gravity: a stretch below the lowest monitor near the direction of view, shortened
when the Mac's place is known from Start and from the pointer moving there. The tint is cleared only after 0.8 s and at most every 5 s, because the
layer in the glasses is slow and wears.

Running cool means the glasses' own 60 Hz signal, streams at 30 and two thirds of the brightness. The rate is a display change, so it is veiled.

## 4. Displays are changed so that macOS undoes it

The virtual displays use a private macOS interface (`CGVirtualDisplay`); there is no public one. An update could break it,
and then Start says so and changes nothing. They belong to the process, and arrangements are applied for this app only, so both end with
it even after `kill -9`. Nothing is written to the saved arrangement. Serial numbers stay the same, so macOS recognises the
monitors. The glasses' buttons do not end with the process; `horizon-guardian` is there to give them back.

Arranged too early, macOS arranges new monitors over again. Instead of waiting a fixed time, Horizon arranges as soon as the
monitors are listed, starts the streams meanwhile, and compares with the plan: it must hold for a moment before the session
runs, and for a few seconds afterwards an override is put right. macOS makes monitors one after another, a quarter second each, so only the one
straight ahead is made before the session runs. The others fade in as they come, while the picture still follows the head and a stall cannot be seen. After three tries what macOS wants is accepted.

**macOS 27.0.1 mixes displays up after one goes and another comes** (28 December 2026, seen in small programs without Horizon; probably FB17797423).
Its list is filled by place: after a removal the later displays move down, and the next new one lands in a place a living display once had. Then:

- *In every running process* the last display before the new one has no modes any more (`CGDisplayCopyDisplayMode` is nil); its bounds stay right. New processes
  see everything. So `Displays.seen` falls back to the bounds, and `Displays.apply` starts the app once more with `--set-display` for such a display.
- *For screen recording, in new processes too*, a stream of the new display shows a neighbour's picture. No filter or setting helps, `replayd` cannot be
  restarted, and stopping and starting Horizon does not help. Screenshots are right. So each new stream must show a `Marker` before its monitor is shown; if it
  does not, another monitor is made for the slot, in the next place, and the wrong one removed after that. The copy needs another serial number: of two with the
  same one macOS shows only one. A helper process would not help.

It takes unplugged glasses, or a monitor removed and another added. A film of the glasses' own display is wrong then too, which only matters to `scripts/eval.sh`.

**macOS may keep a new monitor off until its question is answered.** On 29 December 2026 the first ultrawide monitor (serial 101) was made at once, but macOS asked on the Mac's
screen what to do with the new display, and showed it 9.2 s later, when that was answered. Horizon had given up after 4.5 s and never looked again: 53 s of black. So a monitor that
was made is waited for without end (`MonitorStep`), the wearer is told where to look, and another layout replaces it. Nobody else documents this; whether macOS remembers the answer is not known.
Meanwhile the glasses' own display must stay parked, also without any monitor: macOS had moved it above the Mac's screen, where the monitors belong, and the pointer, windows and a full-screen
app went onto it unseen. What lands there is brought back or named (`Strays`).

**A wrong size crashes the whole Mac session.** WindowServer drops modes it finds too small beside the others; if the first one, in which a display opens,
is among them, it dies, every app loses its windows' server and only a restart helps. It happened on 28 December 2026 with 3840 × 1080 before 1920 × 1200 at 1×.
So `HZVirtualDisplay` refuses sizes of mixed shapes and any first size not seen working. To add one: let a monitor open in a known size and switch to the
new one live, with the user's permission and their work saved. The simulated glasses never offer their wide signal, so that needs the real ones.

## 4a. The glasses' settings: the user's stay, Horizon's own are put back

The glasses keep settings without power, so a change Horizon makes for a moment would become permanent if it were not undone.
`GlassesControl.set` is for what the user chose. `borrow` and `giveBack` are for everything automatic: the guardian is told what to put
back before the change is sent, so it also holds after `kill -9`. Before putting anything back the setting is read; if it is not what
Horizon made of it, the user changed it and it stays. The guardian waits ten minutes for glasses that were unplugged; after that the change remains.

Measured by others, easy to get wrong:

- An empty request to a setter writes 0. Two changes sent without waiting for the first answer can end on the wrong value.
- For 3 to 5 s after an Ultrawide or 3D change, further display changes are refused with 5001. Others are not.
- Turning Ultrawide on while it is on changes its shape (One Pro). Turning it off leaves the glasses in Anchor, and setting the stabilizer
  puts them in Follow. Horizon does not correct either.
- 10284 switches the space mode: 0 Anchor, 1 Follow, 2 Side View (tested on a One Pro by xreal-deck). 10421 reads it, asked with `18 00`.
  Horizon sends 1, and what was there before to put it back. No public project has an id for Auto Transparency.

**Who turns the picture must be known, never assumed.** The wearer saw monitors tilt against a rolled head and end at a black border that did not move with it (29 December 2026).
Horizon's own part is right: `LevelTests` goes from raw readings to final pixels, 20° of head gives 20° of edge, on time and late. In Anchor the glasses add the same again, and the
border is the edge of their screen, which hangs in the room. Pocket XR had both faults together on a 1S, cured by leaving Anchor (its issues 12 and 31).
Horizon could not see it: it took 10404 for Anchor, which is Spatial Anchor or "get translation", and asked 10421 with `1A 00`, which a 1S only sends back. So:

- `GlassesControl.State.holdsPicture` decides, from 10421. While it says yes Horizon does not turn the picture, so nothing can turn twice.
- `Borrowed.track` borrows Follow and a Screen Size of 100% while Horizon tracks. If the glasses do not name their mode, Follow is sent anyway, and cannot be put back.
  Refused, it is asked for up to four times. In Ultrawide the wearer's own mode is given back.
  The wearer's press back to Anchor stands for that session. The X1 then holds one monitor. So does Side View, whose picture is too small for monitors around.
- From their Anchor back to Follow means what it says when there is one monitor: it moves with the head, until ⌃⌥R or a second monitor. With more, Horizon tracks again.
- If the glasses do not name their mode, every press of their buttons is followed by Follow once more, since it may have brought Anchor unseen.
- The glasses are believed to keep a screen size for each kind of picture. The size borrowed is that of 2D, so it is put back only there; after an end in Ultrawide Horizon writes it
  down and puts it back the next time it sees them in 2D at 100%.
- 100% is the whole view, pixel for pixel. Smaller has a black border, larger is cut off. At any other size `Optics.shown(percent:)` keeps monitors from swimming.
- No fade at the view's edge: in Follow that edge is the lens's own, and a fade would take from the 42° there are.

## 4b. The way out, and the log

On 29 December 2026 the wearer could not get out of Mission Control and unplugged the glasses. Horizon had not crashed and had written nothing down.

- **⌃⌥Escape is held twice**: by Horizon, and by `horizon-guardian --escape`, one for each session (`EscapeGuard`). macOS tells every process that holds a shortcut. The
  guardian asks Horizon to stop and kills it when the main thread does not take that up in 2 s, when stopping takes over 7 s, or on a second press after 1 s. Killing is safe because
  of section 4. Only what `--set-display` changed outlives Horizon, so then the guardian also returns to the saved arrangement.
- It kills its own parent only, checked right before, so it cannot hit another process that got the same number.
- **Another process than the one for the glasses' settings**, which must live on after Horizon is killed and needs no window server.
- **It cannot work** when WindowServer hangs, since no key arrives anywhere; at the login window or lock screen; while an app holds the same shortcut exclusively or
  switches shortcuts off, as remote desktops and virtual machines may. macOS does not say so. `pkill -USR1 -f 'horizon-guardian --escape'`, also over ssh, does the same as a press.
  It does not close Mission Control itself: no public interface does.
- **Watchdog**: `StuckWatch` in Horizon ends a stuck session after 4 or 20 s. The guardian does so after 25 s, for when that thread is stuck as well. Not sooner: how long macOS holds up
  the main thread at worst is not known. The log now measures it ("main thread back: seconds"); shorten it only on such evidence. Sleep, a debugger and pauses of the guardian itself do not count.
- **`EventLog` takes no `String`**, only words from the source, numbers and names of cases, so private text cannot get in by mistake. Of errors only the kind and number. Do not add a way round it.
  At most 8 files of 256 KB, 200 events in 10 s. Written on a thread of low priority; a note costs the caller about a microsecond. Never call it from the drawing thread.

## 5. Text enhancement is on by default

A monitor in space never lands pixel on pixel, so one sample per glasses pixel blurs small text. Horizon uses a bicubic filter (16 samples in one
pass, 9 from a 1× source) as wide as 0.9 glasses pixels are on the monitor, in linear light, held close to the tones around. Judge changes with
`horizon-probe text`, which compares with a real monitor in the same place, under real head motion. Tried and not taken:

- **Four samples and a sharpening step** (before): halos, dark text on white 15% too thin, and up to a third more flicker as the head moves.
- **Lanczos 3**: equal within 1%, with 36 to 49 samples instead of 16. **Filtering in gamma**: light text too thin, dark text too bold; a mix of both gains 5% for twice the samples.
- **Making the 2× picture smaller first** and reading 9 samples of that: flicker 6 to 15% lower, but nearly twice the error and softer (86 and 80% instead of 93 and 89).
- **Snapping the size to exactly 1:1** (1.235 m instead of 1.2): no difference (14.55 against 14.54), since it only holds straight ahead.
- **Slopes from the exact perspective** instead of between neighbouring pixels: not built or measured. The size of a pixel changes by well under 0.1% from one to the next.

Which level and how many samples is decided for the whole monitor, from its size, never per pixel: else a seam wanders over the text as the head turns.
Off in steady mode, where the picture is sent pixel for pixel. The glasses' own enhancement is a separate setting that Horizon does not touch.

### Warping in the bottom corners

Most likely the glasses light their rows one after another, up to 8 ms from top to bottom, and the picture is right for the top. On the recorded head,
turning faster than 20°/s, that alone puts the top corners 0.5 pixels off and the bottom ones 12 (28 at worst), which is what was reported.
`ScanOut` draws each row for its own time and leaves 1. It is **on, from the top**, because that fits the report; nobody has seen the 1S scan, and if all rows
light together, or from the bottom, it makes things as bad or twice as bad. Settings, Picture has Standard, Reversed and Off: turn the head past a monitor's upright edge, which should stay upright.

Not the lens: the factory data does hold a distortion grid (`display_distortion`), but on another 1S it is the same in all four corners (about 25 pixels), and
its wearer saw straight lines without it and bent ones with it, either way round (kevindurb/xreal-linux, `docs/findings.md`). The glasses seem to correct it themselves.

## 6. Interface

A dusk sky with one horizon line: the map *is* the space around you, and monitors are dragged where they should hang.
The warm colour means "here": what is chosen, or the one thing to press.

- **Layouts are pictures, always in sight.** The wearer used one monitor because they could not find how to open another. Built-in layouts cannot be
  deleted, and "Put back" undoes changes to them. Files from before this turn a changed built-in layout into one of the user's own ("My single").
- **One size control.** The picture is mono, so width and distance look the same. Distance stays at 1.6 m; `Placement.size` is the angle.
- **Yaw is not width.** Above or below the horizon a monitor reaches further to the sides, so the old four (upper two 29° up, 44° apart) covered each
  other. `Placement.footprint` counts this. Use it, and the ray test in `LayoutGeometryTests`, for any new layout.
- **Views read `AppModel.look`**, plain values, so `--render-ui` can draw every state without glasses. Add a drawing for each new state.
  SwiftUI passes no clicks or drags to a window that is not on screen, so those need a person or a visible window.

### Menu bar panel and Tidy up

- **The panel never changes height when something is chosen**, and asks no questions: a dialog would close it. What concerns all monitors at once (Transparency) stands
  with brightness, not with the chosen monitor.
- **While the panel or the quick bar is open, macOS's displays are not rearranged** (`waitsToArrange`); only the pictures move. Rearranging may close a menu. Adding and removing still change displays.
- **`MonitorLayout.tidied` does not repair, it chooses**: of all neat arrangements that keep who is beside and above whom, the one nearest to what hangs. It used to bring
  values that nearly agree together, step by step; that left most messes alone, and the limits disturbed each other. Its rules stand at the top of `Tidy.swift`. Twice must be
  the same as once, and built-in layouts must not move. Judge a change by eye: `TIDY_SHEET=/tmp/tidy.png xcrun xctest -XCTest HorizonCoreTests.TidySheet
  .build/debug/HorizonCoreTests.xctest` draws 36 messes before and after. Prices smaller than the difference between two arrangements only; larger ones make it flip.
- **Tidy up levels everything at eye height**, also a layout hung lower on purpose: Recenter decides where that is.
- **What is chosen is `AppModel.selected`, nil for all**, shared by map, menu, window and quick bar.

### Curve, Transparency and the quick bar

- **Bent by length, not by angle** (`Curve`). Strength is distance divided by radius; a monitor keeps its middle, height and length along the arc. Keeping the
  angle to its edges instead, as Pocket XR does, shrinks what the wearer looks at while the slider moves. Past 1 letters at the edges only get wider than in the middle.
- **Each arc is around the monitor's own upright axis**, so above the horizon it faces the wearer, tilted, and gaps between raised neighbours are wedges, as they are when
  flat. One upright wall for all would close them, but squeeze or stretch letters up there by 13 to 24%.
- **`AppModel.layout` is what is saved, `AppModel.shown` is what hangs.** Bent monitors reach further round and sag to the sides, so `MonitorLayout.hung` moves them apart.
  Give views and the session `shown`. An edit takes over what hangs.
- **Each monitor has its own curve** (`Placement.curve`); "all" only sets every one. A bent monitor beside a flat one needs a gap of its own, so in a row of three or
  more `hung` makes the gaps equal again and keeps the monitor nearest straight ahead where it is. It does so only if the gaps were equal before: uneven ones are the user's.
- **The mark is where edge letters are 95% as wide as in the middle**: half for an ordinary monitor, 85% for an ultrawide one.
- **Lean turns a monitor about the level line through its middle** (`Lean`), after it was turned to face the wearer, so 0 is as before lean existed, to the byte. A leaning
  monitor is not as high above its middle as below: use `footprint` or `heightInView`, never `pitch` plus or minus half its height. Its nearer edge reaches further round, so
  `hung` makes room as for a bent one. Focus takes the lean away, because focus is for reading.
- **±20° at most**, from `horizon-probe text --leaning`. A screen high up that stands upright like a wall would need 29° back; that was given up for text one can read.
- **Transparency takes light after toning** and never touches opacity, or monitors behind would shine through. At most 70%, which leaves 9% of the light.
- **The quick bar is a panel on the virtual monitor**, not drawn by Horizon, so the ordinary pointer works on it. It must never become key. Plain Escape is taken from all
  apps only while it is open. While it is open the displays are not rearranged, since that would move it from under the pointer.

In the glasses black is transparent, so Horizon draws nothing there but the monitors and one short note at a time.
A nod or a button never answers an agent; it only opens the app that asks.
