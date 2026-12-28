#!/bin/bash
# The live check: adds real virtual monitors to this Mac for about a minute, measures them, and
# proves they are gone after a normal stop, a kill -9 and a SIGTERM. The screen may flicker. Do not use the Mac meanwhile.
# Run scripts/build-app.sh first. The steps share one set of displays, so they cannot run side by side.
set -uo pipefail
cd "$(dirname "$0")/.."
bin=build/Horizon.app/Contents/MacOS
if [ "${1:-}" != "--changes-my-displays" ]; then sed -n 2,4p "$0"; echo "Add --changes-my-displays to run it."; exit 2; fi
only="${2:-}" # "app" runs just the last part
mkdir -p build/check
displays() { "$bin/horizon-probe" inspect | sed -n '/^Displays/,$p'; }
before="$(displays)"
gone() { sleep 2; [ "$(displays)" = "$before" ] && echo "PASS displays as before after $1" || { echo "FAIL displays differ after $1"; displays; }; }
limit() { local s=$1; shift; perl -e 'alarm shift; exec @ARGV' "$s" "$@"; }

if [ "$only" != app ]; then
echo "== One monitor"
limit 40 "$bin/horizon-probe" displays --count 1 --seconds 2 --changes-my-displays; gone "one monitor"
echo "== Four monitors at 2x, twice in one process"
limit 60 "$bin/horizon-probe" displays --count 4 --hidpi --cycles 2 --seconds 2 --changes-my-displays; gone "four monitors"

echo "== kill -9 with four monitors up"
"$bin/horizon-probe" displays --count 4 --hang --changes-my-displays > build/check/hang.log & pid=$!
for _ in $(seq 60); do grep -q Hanging build/check/hang.log && break; sleep 0.2; done
grep -q Hanging build/check/hang.log && echo "PASS four up before the kill" || echo "FAIL never came up"
kill -9 $pid; wait $pid 2>/dev/null; gone "kill -9"
fi

echo "== The app itself"
data="$(mktemp -d)"
HORIZON_DATA_DIR="$data" "$bin/Horizon" --check-session > build/check/app.log 2>&1 & pid=$!
for _ in $(seq 300); do grep -q READY build/check/app.log && break; kill -0 $pid 2>/dev/null || break; sleep 0.2; done
if grep -q READY build/check/app.log; then ps -o %cpu=,rss= -p $pid | awk '{print "App: " $1 "% CPU, " int($2/1024) " MB resident"}'; fi
began=$(date +%s); kill -TERM $pid 2>/dev/null
for _ in $(seq 50); do kill -0 $pid 2>/dev/null || break; sleep 0.2; done
kill -0 $pid 2>/dev/null && { echo "FAIL the app did not quit in 10 s"; kill -9 $pid; } || { wait $pid; code=$?; echo "PASS the app quit on SIGTERM in about $(( $(date +%s) - began )) s, exit $code (1 means the time limit had to end it)"; }
cat build/check/app.log; gone "the app"
