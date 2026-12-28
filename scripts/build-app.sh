#!/bin/bash
# Builds Slashpad.app into ./build.noindex. With --install, replaces /Applications/Slashpad.app and launches it.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build.noindex/Slashpad.app" # .noindex keeps Spotlight from listing a second copy
VERSION="1.0"

swift build -c release

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Slashpad "$APP/Contents/MacOS/Slashpad"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/*.lproj "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>ko</string>
    </array>
    <key>CFBundleIdentifier</key>
    <string>dev.micheal.Slashpad</string>
    <key>CFBundleName</key>
    <string>Slashpad</string>
    <key>CFBundleDisplayName</key>
    <string>Slashpad</string>
    <key>CFBundleExecutable</key>
    <string>Slashpad</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

# A real signing identity keeps the app's identity the same across builds, so the Keychain's
# "Always Allow" (for an MCP server's sign-in) sticks. Set SLASHPAD_SIGN_IDENTITY to choose one;
# otherwise the first Apple Development certificate is used, or an ad-hoc signature without one.
IDENTITY="${SLASHPAD_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | awk '/"Apple Development/ { print $2; exit }')}"
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Built $APP${IDENTITY:+ (signed with a development certificate)}"

if [[ "${1:-}" == "--install" ]]; then
    DEST="/Applications/Slashpad.app"
    # Graceful quit (SIGTERM) so the running copy saves first.
    pkill -TERM -x Slashpad 2>/dev/null || true
    for _ in {1..20}; do pgrep -x Slashpad >/dev/null || break; sleep 0.1; done
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open "$DEST"
    echo "Installed and launched $DEST"
fi
