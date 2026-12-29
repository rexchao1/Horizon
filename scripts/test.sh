#!/bin/bash
# Every test, one process per bundle, side by side. Needs no hardware and changes nothing.
set -uo pipefail
cd "$(dirname "$0")/.."
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift build --build-tests 2>&1 | grep -E "error:|Build " | sort -u
[ "${PIPESTATUS[0]}" = 0 ] || exit 1
out=build/test; mkdir -p $out; rm -f $out/*
export SWIFT_DETERMINISTIC_HASHING=1 # For the robot: a seed is then the same run every time.
run() { ( perl -e 'alarm 110; exec @ARGV' xcrun xctest "${@:2}" > "$out/$1.log" 2>&1 || echo "$1" >> $out/failed ) & }
for b in .build/debug/*.xctest; do
    n=$(basename "$b" .xctest)
    # These take long, waiting or drawing, so each class runs by itself.
    if [ "$n" = HorizonGlassesTests ] || [ "$n" = HorizonRenderTests ] || [ "$n" = HorizonCoreTests ] || [ "$n" = HorizonGuardTests ]; then
        for c in $(sed -nE 's/^(final )?class ([A-Za-z0-9]+Tests): (XCTestCase|Film).*/\2/p' Tests/$n/*.swift); do run "$n.$c" -XCTest "$n.$c" "$b"; done
    # The robot, docs/robot.md: what it once found, and a few of its random runs. Many more: scripts/robot.sh.
    elif [ "$n" = HorizonRobotTests ]; then for t in testFound testSome testAskedStaysAsked; do run "$n.$t" -XCTest "$n.RobotTests/$t" "$b"; done
    else run "$n" "$b"; fi
done
( perl -e 'alarm 110; exec @ARGV' swift test --skip-build --disable-xctest > $out/swift-testing.log 2>&1 || echo swift-testing >> $out/failed ) &
wait
for f in $out/Horizon*.log; do echo "$(basename "$f" .log): $(grep Executed "$f" | tail -1 | sed 's/^[[:space:]]*//')"; done
grep -h "Test run with [1-9]" $out/swift-testing.log
if [ -f $out/failed ]; then echo "FAILED:"; cat $out/failed; grep -hE "error:|✘" $out/*.log | head -30; exit 1; fi
echo "All passed"
