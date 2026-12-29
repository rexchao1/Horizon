#!/bin/bash
# What Horizon costs live, macOS's own share (WindowServer, replayd) above all. Under a minute; needs no password.
#   scripts/load.sh --uses-my-displays real|simulated [monitors=4]
#       Measures this Mac without Horizon, then with still monitors, then with all of them scrolling, under recorded head motion.
#       Puts the displays back as scripts/eval.sh does. Quit Horizon first; build with scripts/build-app.sh.
#       HORIZON_OUTPUT=direct shows what placing the picture costs.
#   build/Horizon.app/Contents/MacOS/horizon-probe load
#       Only reads, for a look while Horizon is worn.
set -uo pipefail
cd "$(dirname "$0")/.."
if [ "${1:-}" != "--uses-my-displays" ] || [ $# -lt 2 ]; then sed -n 2,8p "$0"; exit 2; fi
kind="$2"; shift 2
probe="${HORIZON_APP:-build/Horizon.app}/Contents/MacOS/horizon-probe"
[ -x "$probe" ] || { echo "Build with scripts/build-app.sh first."; exit 1; }
if pgrep -xq Horizon; then echo "FAIL Horizon is open. Quit it first."; exit 1; fi
log="$(mktemp)"; run=
# Ends the app with it, which puts the displays back.
cleanup() {
    if [ -n "$run" ] && kill -0 $run 2>/dev/null; then pkill -TERM -f '^[^ ]*MacOS/Horizon --eval'; wait $run; fi
    rm -f "$log"
}
trap cleanup EXIT
trap 'exit 1' INT TERM
echo "== without Horizon"; "$probe" load --seconds 5
for busy in "" busy=1; do
    if [ -n "$busy" ]; then echo "== with Horizon, all monitors scrolling"; else echo "== with Horizon, still monitors"; fi
    : > "$log"
    NOW=1 scripts/eval.sh --uses-my-displays "$kind" monitors=4 "$@" seconds=8 $busy > "$log" 2>&1 & run=$!
    # It says so once it runs, and measures 2 s later.
    for _ in $(seq 60); do grep -q "^pacing:" "$log" && break; kill -0 $run 2>/dev/null || break; sleep 0.25; done
    grep -q "^pacing:" "$log" || { cat "$log"; echo "FAIL did not start"; exit 1; }
    sleep 3; "$probe" load --seconds 6
    wait $run; run=
    grep -E "^shake|LATE|SEAMS|PASS|FAIL" "$log"
done
