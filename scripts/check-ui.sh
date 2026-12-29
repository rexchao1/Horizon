#!/bin/bash
# Clicks, drags and types in the real app, on simulated glasses, and reads it back. Build with scripts/build-app.sh first.
#   scripts/check-ui.sh --uses-my-displays-and-mouse [PART...]      every part, or only those named; "list" names them
# Takes the pointer and the keyboard for up to two minutes at a time, so it waits until nobody has touched the Mac for two minutes, and stops
# when the pointer moves by itself. Pictures go to build/ui. Needs Accessibility and Screen Recording for the app it is started from.
set -uo pipefail
cd "$(dirname "$0")/.."
if [ "${1:-}" != "--uses-my-displays-and-mouse" ]; then sed -n 2,6p "$0"; exit 2; fi
shift
out="$PWD/build/ui"; mkdir -p "$out"
if [ "${HORIZON_LOCKED:-}" != 1 ]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
    cp scripts/check-ui.swift "$out/main.swift"
    swiftc -swift-version 5 -O "$out/main.swift" Sources/HorizonCore/BlinkFinder.swift -o "$out/check-ui" || exit 1
    # Under a name of its own, so that window places are not written into the user's settings.
    rm -rf "$out/Horizon.app"; cp -R build/Horizon.app "$out/Horizon.app"
    plutil -replace CFBundleIdentifier -string app.horizon.check "$out/Horizon.app/Contents/Info.plist"
    # And with a Mach-O UUID of its own: macOS keeps Local Network permission by it, and took the real app for this copy (29 December), so
    # that it got no motion and showed one monitor.
    python3 -I -c 'import os, struct, sys
f = open(sys.argv[1], "r+b"); f.seek(16); n = struct.unpack("<I", f.read(4))[0]; at = 32
for _ in range(n):
    f.seek(at); kind, size = struct.unpack("<II", f.read(8))
    if kind == 0x1b: f.write(os.urandom(16)); break
    at += size
else: sys.exit("no UUID")' "$out/Horizon.app/Contents/MacOS/Horizon" || exit 1
    identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
    codesign --force --options runtime --entitlements Resources/Horizon.entitlements --sign "${identity:--}" "$out/Horizon.app" 2>/dev/null || exit 1
    # Waits without the lock, so that others can work meanwhile. The lock ends with the process, however it ends.
    HORIZON_LOCKED=1 exec perl -MFcntl=:flock -e '
        sub idle { `ioreg -c IOHIDSystem -r -d 1` =~ /"HIDIdleTime" = (\d+)/; $1 / 1e9 }
        open(my $l, ">", "/tmp/horizon-displays.lock") or die;
        while (1) { sleep 3 while idle() < 120; flock($l, LOCK_EX) or die; last if idle() >= 120; flock($l, LOCK_UN) }
        my $p = fork; if (!$p) { exec @ARGV or die }
        $SIG{ALRM} = sub { print "FAIL took too long\n"; kill TERM => $p }; alarm 130; waitpid($p, 0); exit($? >> 8)' "$0" --uses-my-displays-and-mouse "$@"
fi
app="$out/Horizon.app/Contents/MacOS"
export HORIZON_GLASSES=simulated HORIZON_REPLAY_MOTION=still HORIZON_DATA_DIR="$(mktemp -d "$out/data.XXXX")"
look() { "$app/horizon-probe" inspect | sed -n '/^Displays/,/^ *[0-9]* "/p' | grep -v '"'; }
"$out/check-ui" remember "$out/before.json" -
before="$(look)"; log="$out/simulator.log"
# Its input stays open for "unplug" and "press".
rm -f "$out/simulator.in"; mkfifo "$out/simulator.in"
"$app/horizon-probe" simulate-glasses < "$out/simulator.in" > "$log" 2>&1 & sim=$!
exec 7> "$out/simulator.in"
horizon= driver=
finish() {
    trap - EXIT TERM
    # Asked nicely first, because that puts the displays back.
    for p in $driver $horizon $sim; do
        kill -TERM "$p" 2>/dev/null
        for _ in $(seq 50); do kill -0 "$p" 2>/dev/null || break; sleep 0.2; done
        kill -KILL "$p" 2>/dev/null
    done
    for _ in $(seq 25); do [ "$(look)" = "$before" ] && break; sleep 0.2; done
    if [ "$(look)" = "$before" ]; then echo "PASS displays exactly as before"; else echo "FAIL displays differ:"; echo "$before"; look; result=1; fi
    "$out/check-ui" restore "$out/before.json" -
    rm -rf "$HORIZON_DATA_DIR" "$out/simulator.in"
    [ -n "$horizon" ] && defaults delete "app.horizon.test.$horizon" 2>/dev/null
    defaults delete app.horizon.check 2>/dev/null
    exit "${result:-1}"
}
trap finish EXIT TERM INT
for _ in $(seq 40); do grep -q READY "$log" && break; sleep 0.25; done
grep -q READY "$log" || { echo "FAIL no simulated glasses"; cat "$log"; exit 1; }
sleep 1
"$app/Horizon" > "$out/app.log" 2>&1 & horizon=$!
"$out/check-ui" "$horizon" "$log" "$HORIZON_DATA_DIR" "$out" "$@" & driver=$!
wait $driver
result=$?
