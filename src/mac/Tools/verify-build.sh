#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
contents="$1/Contents"
sdk=$(xcrun --sdk macosx --show-sdk-version)
minimum=$(plutil -extract LSMinimumSystemVersion raw "$contents/Info.plist")
codesign --verify --strict --deep "$1"
test "$minimum" = 27.0
for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    test "$(plutil -extract "$key" raw "$contents/Info.plist")" = qBittorrent
done
test "$(plutil -extract CFBundleIdentifier raw "$contents/Info.plist")" = io.github.barrosgusta.QBittorrentSwift
test "${sdk%%.*}" -ge 27
test -s "$contents/Resources/Assets.car"
test -s "$contents/Resources/QBittorrent.icns"
test "$(plutil -extract CFBundleIconName raw "$contents/Info.plist")" = QBittorrent
test -s "$contents/PlugIns/tls/libqsecuretransportbackend.dylib"
test -s "$contents/PlugIns/sqldrivers/libqsqlite.dylib"
for binary in "$contents/MacOS/"{qBittorrent,qbt-engine}; do
    test "$(lipo -archs "$binary")" = arm64
    metadata=$(xcrun vtool -arch arm64 -show-build "$binary")
    linked=$(awk '$1=="sdk" {print $2}' <<<"$metadata")
    target=$(awk '$1=="minos" {print $2}' <<<"$metadata")
    echo "$(basename "$binary") · arm64 · minimum macOS $target · linked SDK $linked · selected SDK $sdk"
    test "$target" = "$minimum"
    test "$linked" = "$sdk"
    if LC_ALL=C grep -aEq '/Users/|/Volumes/' "$binary"; then
        echo "Local build paths found in $(basename "$binary")." >&2
        exit 1
    fi
done
for binary in "$contents/MacOS/"* "$contents/Frameworks/"*.dylib "$contents/PlugIns/"*/*.dylib; do
    [[ -f "$binary" ]] || continue
    if otool -arch arm64 -L "$binary" | tail -n +2 | grep -E 'Qt(Widgets|Gui)|/opt/homebrew/|/usr/local/|/Volumes/|/Users/'; then
        echo "Unexpected runtime dependency in $(basename "$binary")." >&2
        exit 1
    fi
done
