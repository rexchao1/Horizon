#!/bin/bash
# Uses Horizon at random, on displays, glasses and a clock that are not there, and says which steps break what: docs/robot.md.
#   scripts/robot.sh 1-2000 [jobs=6]     these seeds, side by side at low priority; about 15 a second. Failures come shortened, with their seed.
#   scripts/robot.sh "start; wait 300; unplug; settle" [SEED]     only these steps, with what Horizon says of itself on the way
# Touches nothing on this Mac. For the same on real displays: scripts/robot-live.sh.
set -uo pipefail
cd "$(dirname "$0")/.."
if [ $# = 0 ]; then sed -n 2,5p "$0"; exit 2; fi
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out=build/robot; mkdir -p $out
swift build -c release --build-tests -Xswiftc -enable-testing > $out/build.log 2>&1 || { grep error: $out/build.log; exit 1; }
export SWIFT_DETERMINISTIC_HASHING=1 # Or a seed would not be the same run twice.
run() { nice -n 10 xcrun xctest -XCTest "HorizonRobotTests.RobotTests/$1" .build/release/HorizonRobotTests.xctest 2>&1; }
case "$1" in
[0-9]*-[0-9]*) ;;
*) ROBOT_STEPS="$1" ROBOT_SEED="${2:-1}" run testGivenSteps | grep -v "^Test "; exit;;
esac
from=${1%-*} to=${1#*-} jobs="${2:-jobs=6}"; jobs=${jobs#jobs=}
rm -f $out/part-*
# Many short ones, so that a crash costs little and memory stays small.
part=50
part() {
    a=$1 b=$(($1 + part - 1)); [ $b -gt $to ] && b=$to
    ROBOT_SEEDS=$a-$b run testSeeds > $out/part-$a.log
    grep -q "^RUNS" $out/part-$a.log || echo "DIED in $a-$b after $(grep "^AT" $out/part-$a.log | tail -1): $(grep -E "Fatal" $out/part-$a.log | tail -1)" >> $out/part-$a.log
}
export -f run part; export out to part
seq "$from" $part "$to" | xargs -P "$jobs" -n 1 bash -c 'part $0'
grep -hE -A2 "^SEED|^DIED" $out/part-*.log | grep -vE "^--|^RUNS|^Test|^SEED .* DONE"
echo "$(cat $out/part-*.log | awk '/^RUNS/ {n += $2; m += $3} END {printf "%d runs, %d hours of use", n, m / 60}')"
! grep -qE "^SEED|^DIED" $out/part-*.log
