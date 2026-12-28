#!/bin/bash
# Every test, one process per bundle, side by side. Needs no hardware and changes nothing.
set -uo pipefail
cd "$(dirname "$0")/.."
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift build --build-tests 2>&1 | grep -E "error:|Build " | sort -u
[ "${PIPESTATUS[0]}" = 0 ] || exit 1
out=build/test; mkdir -p $out; rm -f $out/*
for b in .build/debug/*.xctest; do
    n=$(basename "$b" .xctest)
    ( perl -e 'alarm 110; exec @ARGV' xcrun xctest "$b" > "$out/$n.log" 2>&1 || echo "$n" >> $out/failed ) &
done
( perl -e 'alarm 110; exec @ARGV' swift test --skip-build --disable-xctest > $out/swift-testing.log 2>&1 || echo swift-testing >> $out/failed ) &
wait
for f in $out/Horizon*.log; do echo "$(basename "$f" .log): $(grep Executed "$f" | tail -1 | sed 's/^[[:space:]]*//')"; done
grep -h "Test run with [1-9]" $out/swift-testing.log
if [ -f $out/failed ]; then echo "FAILED:"; cat $out/failed; grep -hE "error:|✘" $out/*.log | head -30; exit 1; fi
echo "All passed"
