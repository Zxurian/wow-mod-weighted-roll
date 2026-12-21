#!/bin/sh
# Syntax-checks the addon with Lua 5.1 (WoW's runtime) and runs every
# tools/test/test_*.lua against it. Needs Docker (no local Lua here).
set -e
root=$(cd "$(dirname "$0")/../.." && pwd)
docker run --rm -v "$root":/src:ro -w /src alpine:3.20 sh -c '
    apk add -q lua5.1 >/dev/null || exit 1
    luac5.1 -p WeightedRoll.lua Changelog.lua && echo "syntax ok" || exit 1
    status=0
    for t in tools/test/test_*.lua; do
        lua5.1 "$t" || status=1
    done
    exit $status
'
