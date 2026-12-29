# Horizon

- `docs/decisions.md`: read before changing tracking, capture, virtual displays, glasses control or licensing.
- `docs/status.md`: read before claiming that something works; update it when you prove or disprove something.
- `docs/hardware-test.md`: read when the glasses are connected.
- `docs/comfort.md`: read before changing sizes, brightness, colours or default layouts.

- `scripts/eval.sh`: run without arguments to read how the app judges itself, on the real glasses or on simulated ones
  (`horizon-probe simulate-glasses`), with nobody wearing them. Use it before asking someone to look.

- `horizon-probe events` (or `events marks`): what Horizon did in the last session, or before someone pressed ⌃⌥W ("something went wrong") or ⌃⌥Escape.
  Read it first when the user reports a problem. Reads only. New code notes what matters with `Events.note`, never with names, titles or keys.

- `scripts/load.sh`: run without arguments to read how GPU time, processor and energy are measured live, by process and without a password.
  `horizon-probe work` does it offscreen. Use them before and after a change to drawing or capture.

- `scripts/robot.sh 1-600`: uses Horizon at random, without displays or glasses, and shortens what fails. Run it after changing the session, the arrangement or the glasses'
  settings. `docs/robot.md`: read before changing what it checks, or when a stand-in is in the way. `scripts/robot-live.sh` does it on real displays: only with permission.

- `scripts/check-ui.sh`: run without arguments to read how the interface is clicked, dragged and typed in by a script, on simulated glasses.
  Use it after changing a view. Only with permission to use this Mac's displays and mouse.

Rules that are easy to break:

- This Mac is in use. Ask before running anything that adds displays (`scripts/check-displays.sh`, `horizon-probe displays`,
  Start in the app). To see the interface without opening it: `HORIZON_DATA_DIR=$(mktemp -d) .build/debug/Horizon --render-ui DIR`.
- Never give macOS a virtual display size outside `refusalForSizes` in `CVirtualDisplay.m`: one crashed WindowServer and the whole login session. How to add one: `docs/decisions.md` 4.
- Never copy from AR Workspace Manager: its licence cannot be combined with ours.
- Glasses commands go through the allow-list in `ControlWire.swift`. Never add 10079 or 10325 to 10328 (EDID, firmware).
- Builds need `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Run `scripts/test.sh`. Tests are split between XCTest and Swift Testing, one bundle per target, so other ways may run 0 tests and pass.
