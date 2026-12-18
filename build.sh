#!/bin/bash
# Builds Yap.app into ./build. Pass --install to copy it to /Applications and start it.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Yap.app
# macOS ties the Accessibility permission and the settings to the bundle id.
BUNDLE_ID="${BUNDLE_ID:-dev.slackers.yap}"
VERSION="${VERSION:-1.0.2}"
swift build -c release

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Yap "$APP/Contents/MacOS/Yap"

# Yap's skills (yap-briefing, yap-tour, yap-check), installed into ~/.claude/skills when Yap connects.
for skill in Skill/*; do cp -R "$skill" "$APP/Contents/Resources/"; done

# Licenses of what Yap builds on (FluidAudio, Kokoro).
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
cp -R ThirdPartyLicenses "$APP/Contents/Resources/"

# App icon
mkdir -p build/tmp
swiftc -O Tools/icon/main.swift -o build/tmp/icon
build/tmp/icon build/tmp/Yap.iconset build/icon.png
iconutil -c icns build/tmp/Yap.iconset -o "$APP/Contents/Resources/Yap.icns"
rm -rf build/tmp

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>Yap</string>
    <key>CFBundleDisplayName</key><string>Yap</string>
    <key>CFBundleExecutable</key><string>Yap</string>
    <key>CFBundleIconFile</key><string>Yap</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# A stable identity keeps the Accessibility permission across rebuilds
# (ad-hoc signatures change with every build).
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -v REVOKED | grep "Apple Development" | head -1 | awk '{print $2}')}"
SIGN_FLAGS=(--force --options runtime)
[[ -n "$IDENTITY" ]] && SIGN_FLAGS+=(--timestamp)
codesign "${SIGN_FLAGS[@]}" --sign "${IDENTITY:--}" "$APP"
echo "Built $APP $VERSION ($BUNDLE_ID, signed with ${IDENTITY:-ad-hoc})"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x Yap || true
    rm -rf /Applications/Yap.app
    cp -R "$APP" /Applications/
    open /Applications/Yap.app
    echo "Installed to /Applications/Yap.app"
fi
