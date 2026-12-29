#!/bin/bash
# Judges the real app with nobody wearing the glasses. Build with scripts/build-app.sh first.
#   scripts/eval.sh --uses-my-displays real [monitors=1] [seconds=30] [busy=1]
#       On the real glasses: plays back recorded head motion and compares every picture with where the head then was.
#       HORIZON_OUTPUT=direct is the way before, which tears, =queued macOS's own frame queue; HORIZON_REPLAY_MOTION=file.f64 plays another recording.
#       Against late pictures, one or more: HORIZON_DIRECT=1 or =sync, HORIZON_WARM=1, HORIZON_REALTIME=1, HORIZON_TIMED=1 (docs/decisions.md 1).
#   scripts/eval.sh --uses-my-displays simulated look=1
#       On simulated glasses: adds, removes, pauses... while filming, and finds blinks and jumps. Stills in build/look.
#       look=2: other refresh rate, glasses unplugged and back, another screen beside them, Anchor. look=3: only unplugged and back.
#   scripts/eval.sh --uses-my-displays simulated start=2         how long starting takes; HORIZON_TRY="listedQuiet=0;fade=0" compares
#   scripts/eval.sh --uses-my-displays simulated [monitors=...]   the first one without glasses; its times mean little.
# Takes over the displays, so runs queue up, and each waits until nobody has touched the Mac for two minutes (NOW=1 does not).
set -uo pipefail
cd "$(dirname "$0")/.."
if [ "${1:-}" != "--uses-my-displays" ]; then sed -n 2,13p "$0"; exit 2; fi
kind="${2:-}"; shift 2
if [ "${HORIZON_LOCKED:-}" != 1 ]; then
    # The lock ends with this process, however it ends.
    HORIZON_LOCKED=1 exec perl -MFcntl=:flock -e 'open(my $l, ">", "/tmp/horizon-displays.lock") or die; flock($l, LOCK_EX) or die; my $p = fork; if (!$p) { exec @ARGV or die } waitpid($p, 0); exit($? >> 8)' "$0" --uses-my-displays "$kind" "$@"
fi
idle() { ioreg -c IOHIDSystem -r -d 1 | awk '/"HIDIdleTime"/ {print int($3 / 1000000000)}'; }
if [ "${NOW:-}" != 1 ]; then while [ "$(idle)" -lt 120 ]; do sleep 5; done; fi
app="${HORIZON_APP:-build/Horizon.app}/Contents/MacOS"
export HORIZON_DATA_DIR="$(mktemp -d)"
motion="$HOME/Library/Application Support/Horizon/recordings/worn-2026-12-28.f64"
case " $* " in *" look="*) motion=still;; esac
export HORIZON_REPLAY_MOTION="${HORIZON_REPLAY_MOTION:-$motion}"
if [ "$kind" = simulated ]; then
    export HORIZON_GLASSES=simulated
    log="$(mktemp)"
    export HORIZON_SIMULATOR="$HORIZON_DATA_DIR/simulator"; mkfifo "$HORIZON_SIMULATOR"
    # Open for both, so that it neither waits for a writer nor ends with the first.
    "$app/horizon-probe" simulate-glasses <> "$HORIZON_SIMULATOR" > "$log" 2>&1 & sim=$!
    trap 'kill -TERM $sim 2>/dev/null; wait $sim 2>/dev/null' EXIT
    for _ in $(seq 40); do grep -q READY "$log" && break; sleep 0.25; done
    grep -q READY "$log" || { echo "FAIL no simulated glasses"; cat "$log"; exit 1; }
    sleep 1
elif [ "$kind" != real ]; then echo "real or simulated?"; exit 2
elif pgrep -xq Horizon; then echo "FAIL Horizon is open. Quit it first."; exit 1; fi
perl -e '$p = fork; if (!$p) { exec @ARGV or die } $SIG{ALRM} = sub { print "FAIL took too long\n"; kill TERM => $p; sleep 10; kill KILL => $p }; alarm 240; waitpid($p, 0); exit($? >> 8)' "$app/Horizon" --eval "$@"
