#!/bin/sh
# Builds RouterPilot with Swift Package Manager (no Xcode needed) and wraps
# the binary into dist/RouterPilot.app so it launches like a normal Mac app.
set -e
cd "$(dirname "$0")/.."

# SwiftUI on this SDK needs the SwiftUIMacros plugin, which only ships inside
# Xcode. Command Line Tools alone cannot compile @State. Prefer an installed
# Xcode (release or beta) without touching xcode-select.
if [ -z "$DEVELOPER_DIR" ]; then
	for x in /Applications/Xcode.app /Applications/Xcode-beta.app; do
		if [ -d "$x/Contents/Developer" ]; then
			export DEVELOPER_DIR="$x/Contents/Developer"
			break
		fi
	done
fi

swift build -c release 2>&1 | grep -vE "org.swift.swiftpm" | tail -3

APP=dist/RouterPilot.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/RouterPilot "$APP/Contents/MacOS/RouterPilot"

cat > "$APP/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>RouterPilot</string>
	<key>CFBundleDisplayName</key><string>RouterPilot</string>
	<key>CFBundleIdentifier</key><string>local.vanya.routerpilot</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>CFBundleShortVersionString</key><string>0.1</string>
	<key>CFBundleExecutable</key><string>RouterPilot</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSPrincipalClass</key><string>NSApplication</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIconName</key><string>AppIcon</string>
</dict>
</plist>
EOF

if [ -f Resources/AppIcon.icns ]; then
	cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "built: $APP"
