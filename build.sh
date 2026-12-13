#!/bin/bash
# Сборка приложения-виджета
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/OpenRouter Widget.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ компилирую…"
swiftc -O -swift-version 5 Sources/main.swift \
    -o "$APP/Contents/MacOS/OpenRWWidget" \
    -framework Cocoa

cp Info.plist "$APP/Contents/Info.plist"
cp Assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "✓ готово: $APP"
