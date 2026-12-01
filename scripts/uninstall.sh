#!/bin/zsh
# Removes the agent. SIGTERM makes it unlock first; the map is also cleared here in case it was not running.
set -u
LABEL="com.dq4443.crush80-lock"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
# With the agent gone, unlock clears the map on every device in the config (Bluetooth and the dongle).
"$HOME/.local/bin/crush80" unlock >/dev/null 2>&1
# Bluetooth, USB cable and 2.4 GHz dongle, in case the config does not list all of them.
for match in '{"VendorID":9306,"ProductID":33398}' '{"VendorID":12815,"ProductID":20565}' '{"VendorID":12815,"ProductID":20616}'; do
  hidutil property --matching "$match" --set '{"UserKeyMapping":[]}' >/dev/null
done
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/.local/bin/crush80"
rm -rf "$HOME/Applications/Crush80Lock.app"
echo "Removed. Config kept at ~/.config/crush80-remap/config.json"
