#!/bin/bash
# Build "Cooldown.app" into build/. With --install, also copy it to ~/Applications and (re)start it.
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f Resources/AppIcon.icns ] || swift scripts/make-icon.swift Resources/AppIcon.icns

swift build -c release
APP="build/Cooldown.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Cooldown "$APP/Contents/MacOS/Cooldown"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/Sounds "$APP/Contents/Resources/Sounds"
cp Resources/demo-session.csv "$APP/Contents/Resources/demo-session.csv"

# Ad-hoc signature whose designated requirement names only the bundle id, so macOS keeps the
# Bluetooth permission across rebuilds instead of asking again each time.
codesign --force -s - -i io.github.kennethjsmith.cooldown -r='designated => identifier "io.github.kennethjsmith.cooldown"' "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
    DEST="$HOME/Applications/Cooldown.app"
    pkill -x Cooldown 2>/dev/null && sleep 0.5 || true
    rm -rf "$DEST"
    mkdir -p "$HOME/Applications"
    ditto "$APP" "$DEST"
    open "$DEST"
    echo "Installed and started $DEST"
fi
