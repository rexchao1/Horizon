# Horizon

Four real Mac monitors around you, in XREAL 1S glasses.

Horizon adds up to four virtual monitors to this Mac, 1920 × 1200 by default, and holds them in place in space as you turn
your head. They are ordinary macOS displays: windows, Spaces, the keyboard and the mouse work as usual, and the
MacBook's own screen stays on. When Horizon stops, they are gone and your displays are as before.

<img src="docs/menu.png" width="400" alt="Horizon's menu: a map of three monitors that can be dragged, with size, curve and brightness below">

**This is an early version.** It has been worn on one pair of XREAL 1S (firmware 1.8.1) and one Mac. Other glasses are untested.
It uses private macOS interfaces to make the monitors, so a macOS update may break it. Save your work before you try it, and read [Stop](#stop) first.

Known problems:

- macOS may ask on the Mac's screen what to do with a new monitor, and keeps it off until you choose to extend.
- Mission Control was once left showing after Horizon had quit. The cause is not known.
- The newest changes around Ultrawide, Anchor and Follow have only run on simulated glasses.

[docs/status.md](docs/status.md) says in detail what is proven and what is not.

## Build and open

Needs an Apple silicon Mac and Xcode. Developed on macOS 27.0.1 with Xcode 27.3.

```sh
scripts/build-app.sh
open build/Horizon.app
```

Opening it changes nothing. **Start** adds the monitors, and asks for Screen Recording the first time, which is how the
monitors' pictures reach the glasses. No picture is recorded or stored. Horizon only notes what it did itself (see below). Without glasses, Start runs in Preview: the
monitors are real, and you turn your head by dragging.

## Stop

**⌃⌥ Escape** works from anywhere, also when Horizon no longer answers: a second small process hears it too, waits two seconds,
and then ends Horizon by force. Stop, quitting and `kill` end it too. If Horizon crashes, macOS removes the
monitors itself. If the screens ever look wrong: quit Horizon, unplug the glasses, and log out if that is not enough.

## Shortcuts, only while Horizon is on

| ⌃⌥ | |
| --- | --- |
| 1 to 4 | Focus a monitor: it comes to the front, pixel for pixel. Again to leave |
| F, Tab | Focus the one you look at, or the next one |
| R, ⇧R | Recenter, or recenter and set this head position as level |
| H | Pause, or show the picture again |
| P | Bring the pointer to where you look |
| E | Text enhancement, on or off |
| G | Glance: time, agents, music |
| V | Voice command, if turned on |
| ⇧1 to ⇧4, ⇧0 | Send the front window to a monitor, or back to the Mac (needs Accessibility) |
| W | Something went wrong: marks this moment in Horizon's notes |

## Horizon's notes

A small log of what Horizon did: starting and stopping, displays coming and going, settings of the glasses, shortcuts by name, errors.
Never what is on screen, window titles, apps, keys typed, or the glasses' serial number. At most 2 MB, on this Mac only, readable by you only:
`~/Library/Application Support/Horizon/Events`. Read it with `horizon-probe events`.

## What to expect from the glasses

The pair measured shows 49° corner to corner, about 42° × 27°. That is one 1920 × 1200 monitor at a time with sharp text, not four:
the others are there when you turn your head. Seeing more of them at once makes the text smaller than the glasses can draw.

## How smooth it is, and what was cut

Measured on the XREAL 1S at 120 Hz with nobody wearing it, by playing back recorded head motion. "Shake" is how far a monitor strays from its place
from one picture to the next, in pixels of the glasses. Ranges are over several runs.

| | First version | Now |
| --- | --- | --- |
| Shake while the head turns | 3.0 to 5.5 pixels | **0.6 to 1.3** |
| Shake while the head is still | 0.8 pixels | **about 0.3** |
| Pictures torn while turning | 41 to 55% (the version before this one) | **0%** |
| From reading the head to the picture | 33 ms | **about 12.5 ms** |
| Memory of the test tool with four monitors | about 585 MB | **about 240 MB** |
| GPU power, four monitors all changing (offscreen) | 0.60 W | **0.41 W** |

- **The delay was once lower.** Handing pictures straight to the screen took 5 to 6 ms, but tore them. Whole pictures cost about 7 ms more, and turns shake less.
- **Late pictures do not jump.** macOS shows many pictures one refresh late. Each is sent with its right place for the next refreshes too, so a late one still lands where it belongs.
- **Less drawing.** Monitors out of view are captured at 1 to 10 pictures a second instead of 60, and smaller copies of a picture are only made when they are needed.
- **On the glasses,** the GPU of the whole Mac used 0.39 W with four still monitors and 0.55 W with all four scrolling, against 0.09 W without Horizon. One run.

### Compared with other projects

**These are simulations, not a test of the finished apps side by side.** The same recorded head motion went through each project's way of predicting where the head will be:

| Recording | Horizon | Others |
| --- | --- | --- |
| Public, 28 s, XREAL One: shake in turns | 0.9 to 1.0 pixels | [Pocket XR](https://github.com/pocket-xr/pocket-xr-mac), with its smoothing and still lock: 11 to 19 |
| Our own, worn, XREAL 1S: shake in turns, on the half not used for tuning | 0.53 pixels | The methods of [Breezy Desktop](https://github.com/wheaney/breezy-desktop), Monado and ILLIXR: 1.07 or more |

Horizon was tuned for this measure and these glasses; the others support more glasses and have other goals, and Horizon's own prediction started from Pocket XR's.
It has not been measured against the anchor built into the glasses, which runs on their own chip.

How it was measured, and what did not work: [docs/decisions.md](docs/decisions.md) and [docs/status.md](docs/status.md).

## Optional extras, all off at first

- **Agents.** A short note when a T3 Code agent needs you, fails or finishes. Read-only access that you approve in T3 Code.
- **Music.** What Music or Spotify is playing, and play, pause and next.
- **Glasses buttons.** Choose what each press does. The glasses take them back when Horizon stops, even after a crash.
- **Head gestures.** For a few seconds after an agent asks for you: nod twice to open T3 Code, shake twice to dismiss.
- **Voice.** Recognised on this Mac only.

## Tests

`scripts/test.sh` runs every test in about half a minute, needs no hardware and changes nothing. `scripts/check-displays.sh` is the live check: it adds real monitors for
about a minute, so do not use the Mac meanwhile.

## Thanks

Horizon stands on the work of [Pocket XR for Mac](https://github.com/pocket-xr/pocket-xr-mac), whose code it adapts in places, and learned from
[Breezy Desktop](https://github.com/wheaney/breezy-desktop), [one-xr](https://github.com/Skarian/one-xr), [xreal-sense](https://github.com/ruttydm/xreal-sense),
[xreal-deck](https://github.com/btolfa/xreal-deck) and others. [The full list](ThirdParty/README.md) says what came from where.

## Licence

GPL-3.0, because Horizon adapts parts of Pocket XR for Mac. See [ThirdParty/README.md](ThirdParty/README.md) for credits and
what that means for selling it.

Not affiliated with or endorsed by XREAL or Apple.
