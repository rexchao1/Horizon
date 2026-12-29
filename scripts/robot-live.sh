#!/bin/bash
# The robot of docs/robot.md in the real app, with real virtual monitors. For a night: nobody can use the Mac meanwhile. Build with scripts/build-app.sh first.
#   scripts/robot-live.sh --uses-my-displays-and-mouse simulated [from=1] [to=200] [minutes=60]     on simulated glasses
#   scripts/robot-live.sh --uses-my-displays-and-mouse real [from=1] [to=200] [minutes=60]          on the 1S, plugged in and lying still
#   STEPS="start; settle; layout 3; settle" scripts/robot-live.sh --uses-my-displays-and-mouse simulated     only these
# Works in parts of about four minutes. Before each it waits until nobody has touched the Mac for two minutes and no other check uses the displays.
# Ends the part at once when someone does, puts everything back and waits again. Called again with the same numbers it goes on where it was;
# new=1 begins anew. What it found: build/robot-live/KIND/log. Needs Screen Recording for the copy of the app, as check-ui.sh does.
set -uo pipefail
cd "$(dirname "$0")/.."
kind="${2:-}"
if [ "${1:-}" != "--uses-my-displays-and-mouse" ] || { [ "$kind" != simulated ] && [ "$kind" != real ]; }; then sed -n 2,9p "$0"; exit 2; fi
from=1 to=200 minutes=60 new=
for a in "${@:3}"; do case "$a" in from=*|to=*|minutes=*|new=*) declare "$a";; *) echo "? $a"; exit 2;; esac; done
out="$PWD/build/robot-live/$kind"; mkdir -p "$out"
app="$out/Horizon.app/Contents/MacOS"

if [ "${HORIZON_LOCKED:-}" != 1 ]; then
    [ -n "${STEPS:-}" ] && new=1
    # Other numbers are another run.
    [ "$(cat "$out/range" 2>/dev/null)" = "$from-$to" ] || new=1
    [ -n "$new" ] && rm -f "$out/notes.json" "$out/log"
    echo "$from-$to" > "$out/range"
    scripts/test-copy.sh "$out/Horizon.app" || exit 1
    end=$(($(date +%s) + minutes * 60)) result=5
    while [ $result != 0 ] && [ "$(date +%s)" -lt $end ]; do
        # Waits without the lock, so that others can work meanwhile. The lock ends with the process, however it ends.
        HORIZON_LOCKED=1 END=$end perl -MFcntl=:flock -e '
            sub idle { `ioreg -c IOHIDSystem -r -d 1` =~ /"HIDIdleTime" = (\d+)/; $1 / 1e9 }
            open(my $l, ">", "/tmp/horizon-displays.lock") or die;
            while (1) { while (idle() < 120) { exit 5 if time > $ENV{END}; sleep 3 } flock($l, LOCK_EX) or die; last if idle() >= 120; flock($l, LOCK_UN) }
            my $p = fork; if (!$p) { exec @ARGV or die }
            $SIG{TERM} = $SIG{INT} = sub { kill TERM => $p };
            $SIG{ALRM} = sub { print "FAIL took too long\n"; kill TERM => $p }; alarm 420;
            1 while waitpid($p, 0) == -1 && $!{EINTR}; exit($? >> 8)' "$0" "$@"
        result=$?
        # 5: more to do. 3: someone came. Anything else would only go wrong again.
        case $result in 0|3|5) ;; *) echo "Ended with $result. The last lines of $out/log:"; tail -5 "$out/log"; exit 1;; esac
    done
    grep -E -A2 "^FAIL|seeds done|^STOPPED" "$out/log"
    [ $result = 0 ] || echo "Not finished. The same command goes on from here."
    ! grep -q "^FAIL" "$out/log"; exit
fi

if pgrep -xq Horizon; then echo "FAIL Horizon is open. Quit it first." >> "$out/log"; exit 1; fi
HORIZON_DATA_DIR="$(mktemp -d "$out/data.XXXX")"; export HORIZON_DATA_DIR HORIZON_TEST_NAME=robot
look() { "$app/horizon-probe" inspect | sed -n '/^Displays/,/^ *[0-9]* "/p' | grep -v '"'; }
before="$(look)" sim= horizon= result=1
finish() {
    trap - EXIT TERM INT
    # Asked nicely first, because that puts the displays back.
    for p in $horizon $sim; do
        kill -TERM "$p" 2>/dev/null
        for _ in $(seq 60); do kill -0 "$p" 2>/dev/null || break; sleep 0.2; done
        kill -KILL "$p" 2>/dev/null
    done
    for _ in $(seq 25); do [ "$(look)" = "$before" ] && break; sleep 0.2; done
    if [ "$(look)" != "$before" ]; then { echo "FAIL displays differ from before:"; echo "$before"; look; } >> "$out/log"; result=1; fi
    rm -rf "$HORIZON_DATA_DIR"
    defaults delete app.horizon.test.robot 2>/dev/null
    defaults delete app.horizon.check 2>/dev/null
    exit $result
}
trap finish EXIT TERM INT
if [ "$kind" = simulated ]; then
    export HORIZON_GLASSES=simulated HORIZON_REPLAY_MOTION=still HORIZON_SIMULATOR="$HORIZON_DATA_DIR/simulator"
    mkfifo "$HORIZON_SIMULATOR"
    # Open for both, so that it neither waits for a writer nor ends with the first.
    "$app/horizon-probe" simulate-glasses <> "$HORIZON_SIMULATOR" > "$out/simulator.log" 2>&1 & sim=$!
    for _ in $(seq 40); do grep -q READY "$out/simulator.log" && break; sleep 0.25; done
    grep -q READY "$out/simulator.log" || { echo "FAIL no simulated glasses" >> "$out/log"; exit 1; }
    sleep 1
fi
export HORIZON_ROBOT_STEPS="${STEPS:-}"; [ -n "$HORIZON_ROBOT_STEPS" ] || unset HORIZON_ROBOT_STEPS
fresh="fresh=1" stop=$(($(date +%s) + 200))
while :; do
    left=$((stop - $(date +%s))); [ $left -gt 1 ] || left=1
    HORIZON_ROBOT="folder=$out from=$from to=$to seconds=$left $fresh" "$app/Horizon" --robot >> "$out/log" 2>&1 & horizon=$!
    wait $horizon; result=$?; horizon= fresh=
    # The robot has quit or killed the app, as a step: macOS gets a moment to take the monitors away.
    [ $result = 4 ] || [ $result = 137 ] || break
    sleep 2
done
exit $result
