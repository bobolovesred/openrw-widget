#!/bin/bash
# Делает Assets/AppIcon.icns из Assets/icon-raw.jpg (сгенерированная картинка)
set -euo pipefail
cd "$(dirname "$0")"

swift Tools/make-icon.swift "$PWD"

SET="build/AppIcon.iconset"
rm -rf "$SET"
mkdir -p "$SET"

for size in 16 32 128 256 512; do
    sips -z $size $size Assets/icon-1024.png --out "$SET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double Assets/icon-1024.png --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$SET" -o Assets/AppIcon.icns
cp Assets/icon-1024.png Assets/icon.png
echo "✓ Assets/AppIcon.icns"
