#!/bin/bash
# Installs ClaudePad: builds the app, starts it at login, adds the Claude Code
# status hooks, then asks macOS for the Accessibility permission.
set -euo pipefail
cd "$(dirname "$0")"
[ "$(uname)" = Darwin ] || { echo "ClaudePad runs on macOS only." >&2; exit 1; }
command -v swiftc >/dev/null || { echo "Needs the Xcode command line tools: xcode-select --install" >&2; exit 1; }

./build.sh install

AGENT=~/Library/LaunchAgents/app.claudepad.plist
mkdir -p ~/Library/LaunchAgents
sed "s|__HOME__|$HOME|g" app.claudepad.plist > "$AGENT"
DOMAIN="gui/$(id -u)"
launchctl bootout "$DOMAIN/app.claudepad" 2>/dev/null || true
# bootout returns before launchd finishes unloading; wait, then load.
for _ in $(seq 1 20); do
  launchctl print "$DOMAIN/app.claudepad" >/dev/null 2>&1 || break
  sleep 0.5
done
for attempt in 1 2 3; do
  launchctl bootstrap "$DOMAIN" "$AGENT" 2>/dev/null && break
  [ "$attempt" = 3 ] && { echo "could not start the login agent; try: launchctl bootstrap $DOMAIN $AGENT" >&2; exit 1; }
  sleep 1
done
echo "started the ClaudePad login agent"

python3 scripts/hooks.py add

open -n ~/Applications/ClaudePad.app --args request-access
cat <<'MSG'

Almost done:
  1. macOS asks to let ClaudePad control your computer. In System Settings >
     Privacy & Security > Accessibility, switch ClaudePad on.
  2. The first time a top key opens a desktop session, allow ClaudePad to control Claude.
  3. For hold-to-talk in terminal Claude Code, run /voice hold once.

Check it:  ~/Applications/ClaudePad.app/Contents/MacOS/claudepad status
Log:       ~/Library/Logs/claudepad.log
MSG
