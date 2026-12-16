#!/bin/bash
# Remove the Vesper Mac auto-updater LaunchAgent, config, state, cache and logs.
set -euo pipefail

LABEL="app.vesper.updater"
UPDATER_DIR="$HOME/Library/Application Support/VesperUpdater"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  cat <<'EOF'
Usage: uninstall.sh

Unloads the app.vesper.updater LaunchAgent and removes the updater script,
signing stub, config, recorded state, cached IPAs and logs for this user.
Vesper on the iPad and the installed provisioning profile are not touched.
EOF
  exit 0
fi

launchctl bootout "gui/$UID/$LABEL" >/dev/null 2>&1 || true
rm -f "$PLIST"
rm -rf "$UPDATER_DIR"
rm -f "$HOME/Library/Logs/VesperUpdater.log" "$HOME/Library/Logs/VesperUpdater.log.1"

echo "Removed Vesper updater ($LABEL)"
echo "  removed: $PLIST"
echo "  removed: $UPDATER_DIR"
echo "  removed: $HOME/Library/Logs/VesperUpdater.log"
