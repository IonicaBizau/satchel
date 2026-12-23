#!/bin/bash
# Builds, then runs the check groups at the same time. Timings run last, alone, so they stay reliable.
cd "$(dirname "$0")/.." || exit 1
swift build --product satchel-check 2>&1 | grep -E "error:" | sort -u
[ "${PIPESTATUS[0]}" = 0 ] || { echo "build failed"; exit 1; }
logs=$(mktemp -d); pids=(); groups=(plain encrypted formats device tools schedule search media)
for g in "${groups[@]}"; do .build/debug/satchel-check "$g" > "$logs/$g" 2>&1 & pids+=($!); done
status=0
for i in "${!pids[@]}"; do wait "${pids[$i]}" || status=1; cat "$logs/${groups[$i]}"; done
.build/debug/satchel-check speed || status=1
rm -r "$logs"; exit $status
