#!/bin/bash
# Speaks each step aloud, and reads head motion and button presses meanwhile. Changes nothing on the glasses.
cd "$(dirname "$0")/.."
p=build/Horizon.app/Contents/MacOS/horizon-probe; log=build/guided.txt; : > $log; : > build/guided-control.txt
step() { echo "== $1" >> $log; say "$1"; sleep "$2"; }
"$p" imu --seconds 24 >> $log 2>&1 &
"$p" control --seconds 52 >> build/guided-control.txt 2>&1 &
step "Look straight ahead" 3
step "Look up at the ceiling" 3
step "Straight ahead" 2.5
step "Look down" 2.5
step "Straight ahead" 2.5
for b in "Press the top button" "Press the bottom button" "Press the rocker forwards" "Press the rocker backwards"; do echo "== $b" >> build/guided-control.txt; say "$b"; sleep 3; done
say "Finished"; wait
grep -E "==|yaw" $log | awk '/==/||NR%2==0'; grep -E "==|heard|PRESS" build/guided-control.txt
