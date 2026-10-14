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

APP=dist/RouterPilot.app
# A failed build must not leave an older app behind that looks fresh.
rm -rf "$APP"

# sh has no pipefail: keep the log in a file so the exit code of swift build
# itself decides, not the filters after it.
LOG=$(mktemp -t routerpilot-build)
trap 'rm -f "$LOG"' EXIT
if ! swift build -c release >"$LOG" 2>&1; then
	grep -E "error:" "$LOG" | cut -c1-300 | head -20 >&2 || true
	echo "build failed, nothing packaged" >&2
	exit 1
fi
grep -vE "org.swift.swiftpm" "$LOG" | tail -3

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/RouterPilot "$APP/Contents/MacOS/RouterPilot"
# Package resources (router pictures) live in their own bundle.
cp -R .build/release/RouterPilot_RouterPilotKit.bundle "$APP/Contents/Resources/"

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
	<!-- The interface is Russian: without this, dates and times follow
	     the system language and come out in English. -->
	<key>CFBundleDevelopmentRegion</key><string>ru</string>
	<key>CFBundleLocalizations</key><array><string>ru</string></array>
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
