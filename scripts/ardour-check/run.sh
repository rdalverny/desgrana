#!/bin/sh
# Loads the Ardour session Desgrana generates for a fixture in a real Ardour 7
# (podman, headless), after moving its folder: prints tracks, regions, sources,
# markers and the peak of the exported mix. A missing source loads silently, so a
# 0 peak means failure.
# Usage: scripts/ardour-check/run.sh <fixture-session-dir> [channel-to-toggle...]
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
here="$root/scripts/ardour-check"
work="$root/var/ardour-check"
image=desgrana-ardour

podman image exists "$image" || podman build -t "$image" -f "$here/Containerfile" "$here"

(cd "$root/desgrana" && swift build --product DesgranaBridge >/dev/null)
mkdir -p "$work"
cc -Wall -I"$root/qt/include" "$here/export.c" -L"$root/desgrana/.build/debug" -lDesgranaBridge \
    -Wl,-rpath,"$root/desgrana/.build/debug" -o "$work/export"

fixture=$1
shift
rm -rf "$work/Check" "$work/moved"
"$work/export" "$fixture" "$work/Check" "$@" >/dev/null
mkdir "$work/moved"
mv "$work/Check" "$work/moved/Check"
session="$work/moved/Check"

podman run --rm -v "$work:$work" -v "$here:/scripts:ro" "$image" sh -c "
    timeout 60 ardour7-lua /scripts/inspect.lua '$session' Check 2>&1 | grep -E '^(track|marker)|ERROR|FATAL|FAIL|xception'
    timeout 60 ardour7-export -o '$work/mix.wav' '$session' Check >/dev/null 2>&1"
python3 -I "$here/peaks.py" "$work/mix.wav"
