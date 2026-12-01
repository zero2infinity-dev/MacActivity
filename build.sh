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
# Sign with a stable local identity if one exists (so macOS privacy permissions such as
# Accessibility survive rebuilds); otherwise fall back to ad-hoc signing.
IDENTITY="MacActivity Local Signing"
if security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
    codesign --force --sign "$IDENTITY" "$APP"
else
    echo "Note: no \"$IDENTITY\" certificate found, signing ad-hoc (permissions reset on rebuild)."
    codesign --force --sign - "$APP"
fi
echo "Built $APP"

if [ "${1:-}" = "install" ]; then
    pkill -x MacActivity 2>/dev/null && sleep 1 || true
    rm -rf /Applications/MacActivity.app
    cp -R "$APP" /Applications/
    open /Applications/MacActivity.app
    echo "Installed to /Applications and launched."
fi
