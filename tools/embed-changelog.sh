#!/bin/sh
# Copies CHANGELOG.md into Changelog.lua so the addon can show it in game.
# Run after editing CHANGELOG.md. The release workflow also runs it before packaging.
set -eu
cd "$(dirname "$0")/.."
if grep -q ']==]' CHANGELOG.md; then
    echo "CHANGELOG.md contains ']==]', which would end the Lua string early." >&2
    exit 1
fi
{
    echo '-- Generated from CHANGELOG.md by tools/embed-changelog.sh. Do not edit by hand.'
    echo 'local _, ns = ...'
    echo 'ns.changelog = [==['
    cat CHANGELOG.md
    echo ']==]'
} > Changelog.lua
