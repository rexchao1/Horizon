#!/bin/bash
# Judges the real app on the real glasses with nobody wearing them: it plays back recorded head motion and compares every
# picture with where the head then was. Takes over the displays, so only one run at a time; the others wait.
# Usage: scripts/eval.sh --uses-my-displays [monitors=1] [seconds=30] [busy=1]   (build with scripts/build-app.sh first)
# HORIZON_OUTPUT=queued compares with macOS's own frame queue. Another recording: HORIZON_REPLAY_MOTION=file.f64
set -uo pipefail
cd "$(dirname "$0")/.."
if [ "${1:-}" != "--uses-my-displays" ]; then sed -n 2,5p "$0"; exit 2; fi
shift
export HORIZON_REPLAY_MOTION="${HORIZON_REPLAY_MOTION:-$HOME/Library/Application Support/Horizon/recordings/worn-2026-12-28.f64}"
export HORIZON_DATA_DIR="$(mktemp -d)"
bin="${HORIZON_APP:-build/Horizon.app}/Contents/MacOS/Horizon"
# The lock ends with this process, however it ends.
exec perl -MFcntl=:flock -e 'open(my $l, ">", "/tmp/horizon-displays.lock") or die; flock($l, LOCK_EX) or die; my $p = fork; if (!$p) { exec @ARGV or die } $SIG{ALRM} = sub { print "FAIL took too long\n"; kill TERM => $p; sleep 10; kill KILL => $p }; alarm 240; waitpid($p, 0); exit($? >> 8)' "$bin" --eval "$@"
