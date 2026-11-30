#!/bin/zsh
# Removes the agent. SIGTERM makes it unlock first; the map is also cleared here in case it was not running.
set -u
LABEL="com.dq4443.crush80-lock"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
# With the agent gone, unlock clears the map on every device in the config (Bluetooth and the dongle).
"$HOME/.local/bin/crush80" unlock >/dev/null 2>&1
hidutil property --matching '{"VendorID":9306,"ProductID":33398}' --set '{"UserKeyMapping":[]}' >/dev/null
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/.local/bin/crush80"
rm -rf "$HOME/Applications/Crush80Lock.app"
echo "Removed. Config kept at ~/.config/crush80-remap/config.json"
