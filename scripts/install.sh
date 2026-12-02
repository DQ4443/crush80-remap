#!/bin/zsh
# Builds, signs and starts Crush80Lock for the current user. Needs no sudo.
set -euo pipefail

cd "${0:A:h}/.."
APP="$HOME/Applications/Crush80Lock.app"
LABEL="com.dq4443.crush80-lock"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
CONFIG="$HOME/.config/crush80-remap/config.json"
BIN="$APP/Contents/MacOS/crush80"

[[ -f ui/index.html && -f ui/layout.js ]] || { echo "ui/index.html or ui/layout.js is missing"; exit 1 }
# The page loads nothing from the network: no remote script, style, image, fetch or socket.
if grep -n -E "(src|href|url\(|fetch\(|WebSocket\(|import)[^\n]{0,40}(https?:)?//[a-z0-9]" ui/index.html ui/layout.js; then
  echo "ui/ refers to a network address; the window's page must be self-contained"; exit 1
fi
swift build -c release --product crush80
swift build -c release --product logic-tests
.build/release/logic-tests | tail -1
# The window's page, loaded in the real web view with canned state (no agent, no keyboard).
CRUSH80_UI_DIR="$PWD/ui" .build/release/crush80 ui-selftest

# Build and sign a staged copy first. The running agent is stopped only once the signed app is ready, so a
# codesign that waits on a keychain dialog never leaves the lock off.
STAGE=".build/stage/Crush80Lock.app"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS"
cp .build/release/crush80 "$STAGE/Contents/MacOS/crush80"
# The window's page. Signed with the app, so it cannot be changed without breaking the signature.
mkdir -p "$STAGE/Contents/Resources"
cp -R ui "$STAGE/Contents/Resources/ui"
# The app icon, built from assets/AppIcon.png (1024x1024, transparent corners).
ICONSET=".build/AppIcon.iconset"
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for n in 16 32 128 256 512; do
  sips -z $n $n assets/AppIcon.png --out "$ICONSET/icon_${n}x${n}.png" >/dev/null
  sips -z $((n*2)) $((n*2)) assets/AppIcon.png --out "$ICONSET/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$STAGE/Contents/Resources/AppIcon.icns"
cat > "$STAGE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$LABEL</string>
<key>CFBundleName</key><string>Crush80Lock</string>
<key>CFBundleExecutable</key><string>crush80</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
EOF

# A real identity keeps the Input Monitoring grant across rebuilds. Ad-hoc is the fallback.
IDENTITY=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)
codesign --force --sign "${IDENTITY:--}" --identifier "$LABEL" "$STAGE"
echo "signed with: ${IDENTITY:-ad-hoc}"

# Everything that can fail happens before the agent stops: the signed app is copied next to the installed one
# and checked there, and the config, the plist and the link are written.
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents" "$HOME/.local/bin" "${CONFIG:h}"
rm -rf "$APP.new" "$APP.old"
cp -R "$STAGE" "$APP.new"
codesign --verify "$APP.new"

[[ -f "$CONFIG" ]] || cat > "$CONFIG" <<EOF
{
  "toggles": [["pause"], ["left_command", "mute"], ["right_command", "mute"]],
  "keys": {},
  "devices": [
    { "vendorID": 9306, "productID": 33398 },
    { "vendorID": 12815, "productID": 20565 },
    { "vendorID": 12815, "productID": 20616 }
  ]
}
EOF

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>$BIN</string><string>agent</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ProcessType</key><string>Interactive</string>
<key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF

ln -sf "$BIN" "$HOME/.local/bin/crush80"

# The swap: stop, two renames, start. From here no failure may end the script before the agent is started
# again, so errexit is off; a failed rename puts the old app back.
set +e
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
[[ -d "$APP" ]] && mv "$APP" "$APP.old"
if ! mv "$APP.new" "$APP"; then
  echo "Could not move the new app into place; keeping the old one."
  [[ -d "$APP.old" ]] && mv "$APP.old" "$APP"
fi
started=1
for attempt in 1 2 3; do
  # bootstrap fails with an input/output error while the old agent is still going down
  launchctl bootstrap "gui/$(id -u)" "$PLIST" 2>/dev/null && { started=0; break }
  sleep 1
done
(( started == 0 )) || { echo "The agent did not start. Run: launchctl bootstrap gui/$(id -u) $PLIST"; exit 1 }
rm -rf "$APP.old"
sleep 1.5
"$BIN" status
