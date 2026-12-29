# The robot

Uses Horizon at random, many things close together, and checks after each burst that all is as it should be. `Robot.swift` holds the steps, the choice, the rules
and the shortening, for two worlds:

| | What is real | Run it |
| --- | --- | --- |
| Without displays (`Tests/HorizonRobotTests`) | Session, scene, control link, guardian's work, all rules. Displays, glasses, recording and time are stood in for | `scripts/robot.sh 1-2000`, about 10 a second. Anyone, any time |
| Live (`RobotLive.swift`) | The whole app and macOS's virtual displays; glasses simulated, or the 1S | `scripts/robot-live.sh`, only with the owner's word. **Never run yet** |

`scripts/robot.sh "start; wait 300; unplug; settle" 7` runs given steps with seed 7 and prints what Horizon and the stand-in for macOS do. The seed decides how macOS and the
glasses behave, so a sequence without its seed may pass. `scripts/test.sh` runs what was found once (`RobotTests.found`) and seeds 1 to 40. Put every new find into that list.

## How the stand-ins hang in

- `Displays.standIn` (`StandIn.swift` in HorizonSystem) replaces macOS's displays, pointer and recording; `Clock.standIn` (HorizonCore) replaces time.
  Functions like `CGDisplayBounds` and `CACurrentMediaTime` are **declared again** in HorizonSystem and Horizon and go through these. So write them as always, but do not call
  `ProcessInfo.systemUptime`, `DispatchQueue.asyncAfter`, `Timer` or `NSScreen.screens` in the session: use `CACurrentMediaTime`, `Clock.after`, `Ticker`, `Displays.screens`.
- Without a stand-in each of these is one check for nil. Drawing, prediction and pacing are not touched.
- Hours pass in seconds, and one seed is always the same run, as long as `SWIFT_DETERMINISTIC_HASHING=1` is set. The scripts do.
- `SimMac` has the bad habits that were seen (decisions.md 3a and 4): it does arrangements over up to 0.8 s later, puts monitors back to their first size when a display comes or goes, records
  the wrong monitor, tells late or more than once, turns a monitor on late or never, mirrors it. How often is made up. It insists at most three times, as Horizon then gives in.

## What should happen

Checked once all has come to rest, which may take 20 s.

| | Around you (Horizon turns the picture) | One held by the glasses, or Ultrawide | Paused | No session |
| --- | --- | --- | --- | --- |
| Who turns | Horizon alone: glasses in Follow at 100% | The glasses alone | nobody, black | the wearer's own mode and size |
| Monitors in the picture | all | one; two side by side in Ultrawide; one ultrawide monitor fills it alone | none | |
| Wearer picks Anchor or Side View | the glasses hold; one monitor | the same | noticed after | theirs |
| Wearer picks Follow again | Horizon tracks; with a single monitor it moves with the head until ⌃⌥R or a second one | Horizon tracks | the same | theirs |
| Ultrawide on, off | one held by the glasses; their mode is given back for it | Horizon tracks again about a second after the picture is back | the same | their size in 2D is put back then |
| Head motion stops, returns | one monitor and a note; around you again | nothing | nothing | |
| Glasses unplugged | waits 30 s with the monitors kept, then stops and says so | the same | the same, still paused | |
| Plugged in again | the picture is back; monitors placed and sized anew | the same | black, back when wanted | |
| Link lost, silent, refusing | goes on as it was; asked again; put back when they answer, by the guardian if Horizon is gone | the same | the same | the same |
| Monitor comes late or never | the others are used at once, and the wearer is told; at the start given up after 60 s | the same | the same | |
| macOS refuses a monitor | said once; tried again after another change, or when the glasses come back | the same | the same | |
| macOS refuses an arrangement | asked four times over 7 s, then said | the same | the same | |
| macOS moves or resizes monitors | put right for 4 s after each arrangement, and after sleep or when a display came or went | the same | the same | |
| Pointer on the glasses' own display | after half a second to the monitor being looked at | the same | the same | left alone |
| Stop, quit, kill, ⌃⌥Escape, at any moment | within 10 s no display of Horizon's is left, the arrangement is the user's, every borrowed setting is given back, the pointer is on a display and free, and Horizon starts again | | | |

Also always: only messages on the allow-list, nothing changed that only the wearer may change, never a size of `refusalForSizes`, no thread or recording left over.

## For the owner to decide

- **Monitors moved or resized in System Settings** more than 4 s after Horizon arranged them stay so until the next change, as before. The pointer's way then no longer matches the room. Put them back always?
- **3D on the glasses** looks to the Mac like Ultrawide, and each eye sees another monitor. Horizon now says so and does nothing more. Pause the picture instead?
- **Glasses plugged in during a preview** are not used until Horizon is stopped and started. Move over by itself?
- **The last screen gone** (lid closed, glasses unplugged) leaves only Horizon's monitors until the 30 s are over. Stop at once?

## Found, not put right

- Horizon is killed while the glasses do not answer or are unplugged, and opened again before they do. The guardian of the first still owes them the old mode, cannot tell the second one's Follow
  from its own, and turns it back; Horizon takes that for the wearer's Anchor and shows one flat monitor. Choosing Follow in the glasses or starting again helps.
  `scripts/robot.sh "start; settle; silent; mode 2; kill; settle" 12280`. The new Horizon would have to take over what the old guardian owes.

## What the stand-ins cannot show

Pixels on the glasses, tearing, blinks and delay (`eval.sh`); Mission Control, Spaces and full screen, which do nothing here; windows moved by Accessibility and what lands behind the picture; real keys,
permissions' own windows and the escape's own process (`EscapeTests`); a stuck main thread or WindowServer; and every habit of macOS or the 1S that nobody has seen yet. That the 1S keeps a screen
size for each kind of picture is believed, not known. Live, the simulated glasses never show the wide picture, because that size crashed WindowServer.
