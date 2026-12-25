#!/bin/sh
# Stops t3-usage-bridge and removes what install.sh put in place. The log file stays.
set -eu

label=com.openusage.t3-usage-bridge

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$label.plist" "$HOME/.local/bin/t3-usage-bridge"

echo "Removed $label."
