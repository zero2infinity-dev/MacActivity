#!/bin/bash
# Builds MacActivity.app into ./build. `./build.sh install` also copies it to
# /Applications and (re)launches it.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/MacActivity.app

if [ ! -f Resources/AppIcon.icns ]; then
    echo "Generating app icon…"
    tmp=$(mktemp -d)
    swift Scripts/make-icon.swift "$tmp/icon.png"
    mkdir "$tmp/AppIcon.iconset"
    for s in 16 32 128 256 512; do
        sips -z $s $s "$tmp/icon.png" --out "$tmp/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
        sips -z $((s*2)) $((s*2)) "$tmp/icon.png" --out "$tmp/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$tmp/AppIcon.iconset" -o Resources/AppIcon.icns
    rm -rf "$tmp"
fi

swift build -c release
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/MacActivity" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "install" ]; then
    pkill -x MacActivity 2>/dev/null && sleep 1 || true
    rm -rf /Applications/MacActivity.app
    cp -R "$APP" /Applications/
    open /Applications/MacActivity.app
    echo "Installed to /Applications and launched."
fi
