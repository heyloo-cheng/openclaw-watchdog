#!/bin/bash
# Install OpenClaw Watchdog as LaunchAgent
set -euo pipefail

WATCHDOG_DIR="${HOME}/.openclaw/watchdog"
SCRIPT_SRC="$(cd "$(dirname "$0")" && pwd)/openclaw-watchdog.sh"
SCRIPT_DST="${WATCHDOG_DIR}/openclaw-watchdog.sh"
PLIST_NAME="ai.openclaw.watchdog"
PLIST_DST="${HOME}/Library/LaunchAgents/${PLIST_NAME}.plist"

echo "📦 Installing OpenClaw Watchdog..."

# 1. Copy script
mkdir -p "${WATCHDOG_DIR}"
cp "${SCRIPT_SRC}" "${SCRIPT_DST}"
chmod 700 "${SCRIPT_DST}"
echo "  ✅ Script → ${SCRIPT_DST}"

# 2. Create LaunchAgent plist
cat > "${PLIST_DST}" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${PLIST_NAME}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>${SCRIPT_DST}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>${WATCHDOG_DIR}/stdout.log</string>
  <key>StandardErrorPath</key>
  <string>${WATCHDOG_DIR}/stderr.log</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
echo "  ✅ Plist → ${PLIST_DST}"

# 3. Load
launchctl unload "${PLIST_DST}" 2>/dev/null || true
launchctl load "${PLIST_DST}"
echo "  ✅ LaunchAgent loaded"

echo ""
echo "🐕 Watchdog installed! Checking every 5 minutes."
echo "   Logs: ${WATCHDOG_DIR}/watchdog.log"
echo "   State: ${WATCHDOG_DIR}/state.json"
echo "   Recovery log: ~/.openclaw/workspace/memory/recovery-log.md"
echo ""
echo "   Uninstall: launchctl unload ${PLIST_DST} && rm ${PLIST_DST} ${SCRIPT_DST}"
