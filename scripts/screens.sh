#!/bin/bash
# Saves a picture of every screen, light and dark at once, using sample data only. Usage: [SATCHEL_ONLY=text] screens.sh OUTDIR
out=${1:?output folder}; mkdir -p "$out/light" "$out/dark"
b="$(dirname "$0")/../build/Satchel.app/Contents/MacOS/Satchel"
SATCHEL_SHOTS=$out/light "$b" > "$out/light.log" 2>&1 & p1=$!
SATCHEL_SHOTS=$out/dark SATCHEL_DARK=1 "$b" > "$out/dark.log" 2>&1 & p2=$!
( sleep "${LIMIT:-90}"; kill $p1 $p2 2>/dev/null ) & w=$!
wait $p1; a=$?; wait $p2; z=$?; kill $w 2>/dev/null
echo "light exit $a, dark exit $z, $(ls "$out/light" | wc -l) + $(ls "$out/dark" | wc -l) pictures"
