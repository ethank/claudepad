#!/bin/bash
# Removes ClaudePad: stops the login agent, removes its hooks and the app.
# Leaves your config (~/.config/claudepad) and log (~/Library/Logs/claudepad.log).
set -euo pipefail
cd "$(dirname "$0")"
launchctl bootout "gui/$(id -u)/app.claudepad" 2>/dev/null || true
rm -f ~/Library/LaunchAgents/app.claudepad.plist
python3 scripts/hooks.py remove
rm -rf ~/Applications/ClaudePad.app
echo "ClaudePad removed. Your config and log stay in ~/.config/claudepad and ~/Library/Logs/claudepad.log."
echo "You can also remove ClaudePad from System Settings > Privacy & Security > Accessibility."
