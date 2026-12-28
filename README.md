# Horizon

Four real Mac monitors around you, in XREAL 1S glasses.

Horizon adds up to four virtual monitors to this Mac, 1920 × 1200 by default, and holds them in place in space as you turn
your head. They are ordinary macOS displays: windows, Spaces, the keyboard and the mouse work as usual, and the
MacBook's own screen stays on. When Horizon stops, they are gone and your displays are as before.

**What is proven and what is not:** [docs/status.md](docs/status.md). Nothing has been tested on the glasses themselves yet;
[docs/hardware-test.md](docs/hardware-test.md) is the list for that.

## Build and open

Needs an Apple silicon Mac and Xcode. Developed on macOS 27.0.1 with Xcode 27.3.

```sh
scripts/build-app.sh
open build/Horizon.app
```

Opening it changes nothing. **Start** adds the monitors, and asks for Screen Recording the first time, which is how the
monitors' pictures reach the glasses. Horizon records and stores nothing. Without glasses, Start runs in Preview: the
monitors are real, and you turn your head by dragging.

## Stop

**⌃⌥ Escape** works from anywhere. So do Stop, quitting, and `kill`. If Horizon crashes, macOS removes the
monitors itself. If the screens ever look wrong: quit Horizon, unplug the glasses, and log out if that is not enough.

## Shortcuts, only while Horizon is on

| ⌃⌥ | |
| --- | --- |
| 1 to 4 | Focus a monitor: it comes to the front, pixel for pixel. Again to leave |
| F, Tab | Focus the one you look at, or the next one |
| R, ⇧R | Recenter, or recenter and set this head position as level |
| S | One steady monitor, held by the glasses' own chip, or all of them around you |
| P | Bring the pointer to where you look |
| E | Text enhancement, on or off |
| G | Glance: time, agents, music |
| V | Voice command, if turned on |
| ⇧1 to ⇧4, ⇧0 | Send the front window to a monitor, or back to the Mac (needs Accessibility) |

## What to expect from the glasses

They show 52° corner to corner, about 45° × 29°. That is one 1920 × 1200 monitor at a time with sharp text, not four:
the others are there when you turn your head. Seeing more of them at once makes the text smaller than the glasses can draw.

## Optional extras, all off at first

- **Agents.** A short note when a T3 Code agent needs you, fails or finishes. Read-only access that you approve in T3 Code.
- **Music.** What Music or Spotify is playing, and play, pause and next.
- **Glasses buttons.** Choose what each press does. The glasses take them back when Horizon stops, even after a crash.
- **Head gestures.** For a few seconds after an agent asks for you: nod twice to open T3 Code, shake twice to dismiss.
- **Voice.** Recognised on this Mac only.

## Tests

`scripts/test.sh` runs every test in about ten seconds, needs no hardware and changes nothing. `scripts/check-displays.sh` is the live check: it adds real monitors for
about a minute, so do not use the Mac meanwhile.

## Licence

GPL-3.0, because Horizon adapts parts of Pocket XR for Mac. See [ThirdParty/README.md](ThirdParty/README.md) for credits and
what that means for selling it.
