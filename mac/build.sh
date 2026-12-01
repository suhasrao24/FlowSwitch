#!/bin/bash
# Builds FlowSwitch.app into ./build, signed with the local "FlowSwitch Local Signing"
# certificate (login keychain) when present, so macOS permissions survive rebuilds.
#   ./build.sh           build only
#   ./build.sh install   build, then replace /Applications/FlowSwitch.app and launch it
# Without that certificate it falls back to ad-hoc signing, and Input Monitoring then has
# to be re-granted after every rebuild (remove the old entry, add the new one).
set -euo pipefail
cd "$(dirname "$0")"

APP=build/FlowSwitch.app
ICNS=icon/AppIcon.icns

# App icon (regenerated only when the drawing script changes)
if [[ ! -f "$ICNS" || icon/make_icon.swift -nt "$ICNS" ]]; then
    TMP=$(mktemp -d)
    swiftc -O icon/make_icon.swift -o "$TMP/make_icon"
    mkdir -p "$TMP/AppIcon.iconset"
    for s in 16 32 128 256 512; do
        "$TMP/make_icon" "$TMP/AppIcon.iconset/icon_${s}x${s}.png" $s >/dev/null
        "$TMP/make_icon" "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" $((s * 2)) >/dev/null
    done
    iconutil -c icns "$TMP/AppIcon.iconset" -o "$ICNS"
    rm -rf "$TMP"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
    Sources/*.swift -o "$APP/Contents/MacOS/FlowSwitch"
cp Info.plist "$APP/Contents/Info.plist"
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"
SIGN_HASH=$(security find-identity -p codesigning 2>/dev/null | awk '/"FlowSwitch Local Signing"/ {print $2; exit}')
if [[ -n "$SIGN_HASH" ]]; then
    codesign --force --sign "$SIGN_HASH" "$APP"
else
    echo "warning: 'FlowSwitch Local Signing' certificate not found, using ad-hoc signing" >&2
    codesign --force --sign - "$APP"
fi
echo "Built $(pwd)/$APP"

if [[ "${1:-}" == "install" ]]; then
    pkill -x FlowSwitch 2>/dev/null || true
    sleep 0.5
    rm -rf /Applications/FlowSwitch.app
    cp -R "$APP" /Applications/FlowSwitch.app
    open /Applications/FlowSwitch.app
    echo "Installed /Applications/FlowSwitch.app"
fi
