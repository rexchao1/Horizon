# Test on the glasses

Do the steps in order and stop when one fails. Steps 1 to 3 change nothing. ⌃⌥Escape stops Horizon at any time.

```sh
cd ~/Projects/Horizon && scripts/build-app.sh
probe=build/Horizon.app/Contents/MacOS/horizon-probe
```

## First, without anybody wearing them

These use the Mac's displays, so ask first and have open work saved. Each films and judges itself; stop at the first crash.

1. `scripts/check-displays.sh --changes-my-displays`
2. `scripts/eval.sh --uses-my-displays simulated start=2`, then the same with `look=1`, `look=2`, `look=3`. All done on 28 December.
3. `scripts/check-ui.sh`, the parts after `size`.
4. With the glasses: `scripts/eval.sh --uses-my-displays real`; plug them out and in, extended and mirrored; leave them out for over 30 s; close and open the
   lid; Pause while starting; Stop while paused; `kill -9` with Low heat on, then compare `horizon-probe settings` with before.

5. Output without tearing, glasses at 120 Hz, Horizon closed: `$probe hand-over --uses-my-displays --out build/check/hand-over.csv` (50 s), then
   `HORIZON_OUTPUT=direct scripts/eval.sh --uses-my-displays real seconds=20 busy=1` and the same without `HORIZON_OUTPUT`. Worn afterwards: Horizon opened with
   `open build/Horizon.app --env HORIZON_OUTPUT=direct` (the old way), and without; turn the head from side to side and look for slices.

## Then, worn

What matters most: does it stand still, do upright edges stay upright (Settings, Picture: Standard, Reversed, Off), does the picture tear.

1. **Seen by the Mac.** Plug the glasses in and run `$probe inspect`.
   Expect a display whose name contains XREAL, 1920x1200 among its modes, and a 169.254.2.x interface.
   No such name: choose it in Settings, Picture. No interface: turn on Ethernet in the glasses' menu.
2. **Motion.** Lay the glasses down, or hold still, and run `$probe imu --seconds 20`. After two seconds turn right, then look up.
   Expect about 1000 more samples each second, yaw rising to the right, pitch rising upwards. Back at the start both should be within 2° of zero.
3. **Settings and buttons, reading only.** Run `$probe control --seconds 30`; press every button; change Follow and Anchor in the menu.
   Expect the glasses to react as usual, and a "heard 10030" line for each press and release. PRESS lines appear only in step 8.
4. **One monitor.** Stabilizer off, the glasses in any mode: Horizon switches them to Follow. In Horizon choose the layout One, Start, then look where you want it and hold still.
   Tilt your head to a shoulder: the monitor stays level. Turn your head slowly, then quickly. The monitor should stay put, without swimming, tilting or shaking. If it trails the head, ⌃⌥=; if it runs ahead, ⌃⌥−. Read 12-point text, dark on white
   and light on dark, with text enhancement on and off (⌃⌥E).
5. **Which holds better?** Stop Horizon, set the glasses to Anchor, and look at the Mac's screen in them. Compare with step 4.
   Then press Start and turn on Ultrawide in their menu: two monitors appear side by side within a few seconds. Check that both stand still and that text is
   readable at 90%. Expect 60 pictures a second there. Set them back to Follow without Ultrawide.
6. **Four monitors.** Stop, choose Three + top, Start. Put a window on each, work for 15 minutes, use ⌃⌥1 to 4 and R.
   Note drift (how often you need R), stutter, and whether the Mac gets warm.
7. **Unplugging.** Pull the cable: "Glasses unplugged" appears, windows stay. Plug in within 30 seconds: the picture returns.
   Pull it again and wait 40 seconds: the Mac is as before.
8. **Taking the buttons.** Only if step 3 showed 10030 lines. `$probe control --seconds 20 --take-buttons`, press each, and wait for the end.
   Brightness must work normally again. Then turn on glasses buttons in Settings, start, and Force Quit Horizon: within 20 seconds the buttons
   must work normally. If they ever do not, unplug the glasses.
9. **Extras you want.** AirPods gestures, voice, music, and T3 Code sign-in. Each asks for its own permission.
10. **The way out.** Save your work. `scripts/build-app.sh`, open it, Start, and each time look whether the screens and the mouse are as before afterwards:
    - ⌃⌥Escape: Horizon stops within about two seconds and stays open.
    - Start, open Mission Control, ⌃⌥Escape there. If nothing happens, press Escape once and try again, and say so.
    - Start, then in Terminal `kill -STOP $(pgrep -x Horizon)`: the picture stands still, as when Horizon hangs. ⌃⌥Escape: Horizon is gone after about three seconds.
      Should the key do nothing: `kill -9 $(pgrep -x Horizon)`. Open Horizon again: it says why it ended.
    - Start, ⌃⌥W: "Noted" in the glasses. Then `$probe events` shows the session and `$probe events marks` that moment.
11. **Changing over.** From three monitors choose one ultrawide monitor. If macOS asks something on the Mac's screen, wait 15 seconds first: a note in the glasses must say so,
   and the monitor must appear once you choose to extend. Do it again: does macOS still ask? Then with the layout One press the glasses' X button three times: held in place, moves with the
   head, held in place; ⌃⌥R hangs it up again. Turn Ultrawide on and off in their menu, stop, and look whether mode and screen size are what they were.
   Last, throw a full-screen app onto the glasses' own display in Mission Control: it must come back to the Mac within about six seconds, or be named.

Send back: the output of steps 1 to 3, and one line for each other step. The output contains no serial number.
