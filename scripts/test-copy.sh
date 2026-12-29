#!/bin/bash
# A copy of build/Horizon.app for tests that use the real app: scripts/test-copy.sh WHERE.app
set -uo pipefail
cd "$(dirname "$0")/.."
to="${1:?where to}"
# Under a name of its own, so that window places are not written into the user's settings.
rm -rf "$to"; mkdir -p "$(dirname "$to")"; cp -R build/Horizon.app "$to" || exit 1
plutil -replace CFBundleIdentifier -string app.horizon.check "$to/Contents/Info.plist"
# And with a Mach-O UUID of its own: macOS keeps Local Network permission by it, and took the real app for this copy (29 December), so
# that it got no motion and showed one monitor.
python3 -I -c 'import os, struct, sys
f = open(sys.argv[1], "r+b"); f.seek(16); n = struct.unpack("<I", f.read(4))[0]; at = 32
for _ in range(n):
    f.seek(at); kind, size = struct.unpack("<II", f.read(8))
    if kind == 0x1b: f.write(os.urandom(16)); break
    at += size
else: sys.exit("no UUID")' "$to/Contents/MacOS/Horizon" || exit 1
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
codesign --force --options runtime --entitlements Resources/Horizon.entitlements --sign "${identity:--}" "$to" 2>/dev/null || exit 1
