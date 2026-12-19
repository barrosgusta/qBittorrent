#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd "$(dirname "$0")"
root=$(cd ../.. && pwd -P)
out=${1:-"$root/build/macos"}
mkdir -p "$out"
out=$(cd "$out" && pwd -P)
app="$out/qBittorrent.app"
if [[ -e "$app" || -L "$app" ]]; then
    echo "Choose a fresh output directory to keep the previous bundle intact." >&2
    exit 1
fi
work=$(mktemp -d "$out/.packaging.XXXXXX")
trap 'rm -rf "$work"' EXIT
export CLANG_MODULE_CACHE_PATH="$out/modules" TMPDIR="$work/tmp/"
mkdir -p "$TMPDIR"
sdk=$(xcrun --sdk macosx --show-sdk-version)
target=$(plutil -extract LSMinimumSystemVersion raw Packaging/Info.plist)
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
engine=${QBT_ENGINE_BUILD:-"$out/engine"}
cmake -S "$root" -B "$engine" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET="$target" \
    -DGUI=OFF -DWEBUI=OFF -DPLUGINS=OFF -DSTACKTRACE=OFF -DSWIFTUI=ON
cmake --build "$engine" --target qbt_app --parallel "${JOBS:-6}"
options=(-c release --scratch-path "$out/swift" --sdk "$SDKROOT" -Xswiftc -warnings-as-errors
    -Xlinker -platform_version -Xlinker macos -Xlinker "$target" -Xlinker "$sdk")
swift build "${options[@]}"
bin=$(swift build "${options[@]}" --show-bin-path)

bundle="$work/qbittorrent-nox.app"
ditto "$engine/qbittorrent-nox.app" "$bundle"
contents="$bundle/Contents"
resources="$contents/Resources"
macdeployqt "$bundle" -no-plugins -no-codesign -no-strip
plugins=$(qmake -query QT_INSTALL_PLUGINS)
for plugin in tls/libqsecuretransportbackend.dylib sqldrivers/libqsqlite.dylib networkinformation/libqapplenetworkinformation.dylib; do
    mkdir -p "$contents/PlugIns/$(dirname "$plugin")"
    cp "$plugins/$plugin" "$contents/PlugIns/$plugin"
done
mv "$contents/MacOS/qbittorrent-nox" "$contents/MacOS/qbt-engine"
cp "$bin/QBittorrentMac" "$contents/MacOS/qBittorrent"
cp Packaging/Info.plist "$contents/"
cp "$root"/{COPYING,COPYING.GPLv2,COPYING.GPLv3,AUTHORS} "$resources/"
xcrun actool --output-format human-readable-text --notices --warnings --platform macosx \
    --minimum-deployment-target "$target" --target-device mac --app-icon QBittorrent \
    --output-partial-info-plist "$work/icon.plist" --compile "$resources" "$PWD/Packaging/QBittorrent.icon"
/usr/libexec/PlistBuddy -c "Merge '$work/icon.plist'" "$contents/Info.plist"
plutil -lint "$contents/Info.plist"
for binary in "$contents/MacOS/"*; do
    xcrun strip -S -x "$binary"
done
sign=(codesign --force --options runtime --sign "${SIGN_IDENTITY:--}")
if [[ -n "${SIGN_IDENTITY:-}" ]]; then sign+=(--timestamp); fi
for item in "$contents/Frameworks/"* "$contents/PlugIns/"*/*.dylib; do
    "${sign[@]}" "$item"
done
# Ad hoc signatures do not carry a shared Team ID for the engine and its dylibs.
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    "${sign[@]}" "$contents/MacOS/qbt-engine"
else
    codesign --force --sign - "$contents/MacOS/qbt-engine"
fi
"${sign[@]}" "$bundle"
./Tools/verify-build.sh "$bundle"
mv "$bundle" "$app"
echo "Built $app"
