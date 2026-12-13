#!/bin/bash
# Установка виджета: сборка, ключ, автозапуск
# Ключ: OPENROUTER_API_KEY=sk-or-... ./install.sh
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

KEY="${OPENROUTER_API_KEY:-${1:-}}"
CFG_DIR="$HOME/Library/Application Support/OpenRWWidget"
CFG="$CFG_DIR/config.json"
APP_DST="$HOME/Applications/OpenRouter Widget.app"
AGENT="$HOME/Library/LaunchAgents/com.openrw.widget.plist"

# 1. Конфиг с ключом (права 600)
mkdir -p "$CFG_DIR"
chmod 700 "$CFG_DIR"
if [ -z "$KEY" ] && [ -f "$CFG" ]; then
    KEY=$(/usr/bin/python3 -c "import json,sys;print(json.load(open(sys.argv[1])).get('apiKey',''))" "$CFG" 2>/dev/null || true)
fi
if [ -z "$KEY" ]; then
    echo "! Ключ не задан. Укажи OPENROUTER_API_KEY=sk-or-... либо впиши apiKey в $CFG"
    exit 1
fi
/usr/bin/python3 - "$CFG" "$KEY" <<'PY'
import json, os, sys
path, key = sys.argv[1], sys.argv[2]
cfg = {}
if os.path.exists(path):
    try:
        cfg = json.load(open(path))
    except Exception:
        cfg = {}
cfg["apiKey"] = key
cfg.setdefault("refreshSeconds", 60)
cfg.setdefault("hideFromScreenCapture", False)
cfg.setdefault("alwaysOnTop", False)
with open(path, "w") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
os.chmod(path, 0o600)
PY
echo "✓ ключ записан в $CFG"

# 2. Приложение
mkdir -p "$HOME/Applications"
/usr/bin/launchctl bootout "gui/$(id -u)/com.openrw.widget" >/dev/null 2>&1 || true
pkill -x OpenRWWidget >/dev/null 2>&1 || true
rm -rf "$APP_DST"
cp -R "dist/OpenRouter Widget.app" "$APP_DST"
echo "✓ приложение: $APP_DST"

# 3. Автозапуск при входе
mkdir -p "$(dirname "$AGENT")"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>com.openrw.widget</string>
    <key>ProgramArguments</key>
    <array><string>$APP_DST/Contents/MacOS/OpenRWWidget</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><false/>
    <key>ProcessType</key><string>Interactive</string>
    <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
PLIST
/usr/bin/launchctl bootstrap "gui/$(id -u)" "$AGENT" 2>/dev/null || /usr/bin/launchctl load "$AGENT" 2>/dev/null || true
echo "✓ автозапуск при входе включён"

sleep 1
if pgrep -x OpenRWWidget >/dev/null; then
    echo "✓ виджет запущен"
else
    open "$APP_DST"
    echo "✓ виджет запущен (через open)"
fi
