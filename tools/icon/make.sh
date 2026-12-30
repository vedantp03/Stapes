#!/bin/bash
# Draws the icon again: Stapes.icns for the app and icon.png for the README.
# Needs Apple's command line tools. Run it after changing make-icon.swift.
set -euo pipefail
cd "$(dirname "$0")"

work=$(mktemp -d "${TMPDIR:-/tmp}/stapes-icon.XXXXXX")
trap 'rm -rf "$work"' EXIT

mkdir "$work/Stapes.iconset"
swiftc -o "$work/make-icon" make-icon.swift
"$work/make-icon" "$work/Stapes.iconset"
iconutil -c icns -o Stapes.icns "$work/Stapes.iconset"
cp "$work/Stapes.iconset/icon_128x128@2x.png" icon.png
