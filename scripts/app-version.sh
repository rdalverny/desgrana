#!/bin/sh
# SPDX-FileCopyrightText: 2026 Romain d'Alverny
# SPDX-License-Identifier: MIT
#
# Version the app reports. Official only on a clean release tag:
#   v1.14.1                   -> 1.14.1
#   v1.14.0-6-g16192c5-dirty  -> 1.14.0+6.g16192c5.dirty
#   16192c5 (no tag)          -> <VERSION>+g16192c5
#   no git                    -> <VERSION>
# Optional $1: a describe string, instead of asking git (for testing).
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
fallback=$(tr -d '[:space:]' < "$root/VERSION")

if [ $# -gt 0 ]; then
    desc=$1
elif ! desc=$(git -C "$root" describe --tags --match 'v[0-9]*' --always --dirty 2>/dev/null); then
    echo "$fallback"
    exit 0
fi

dirty=""
case "$desc" in
    *-dirty) dirty=dirty; desc=${desc%-dirty} ;;
esac

case "$desc" in
    v[0-9]*)
        tag=${desc%%-*}
        base=${tag#v}
        rest=$(printf '%s' "${desc#"$tag"}" | sed 's/^-//; s/-/./g')
        ;;
    *)
        base=$fallback
        rest=g$desc
        ;;
esac

meta=$(printf '%s\n%s\n' "$rest" "$dirty" | sed '/^$/d' | paste -sd. -)

if [ -z "$meta" ]; then
    echo "$base"
    exit 0
fi
echo "$base+$meta"
