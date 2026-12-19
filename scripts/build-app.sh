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
cp Resources/container-migration.plist "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>RouterPilot</string>
	<key>CFBundleDisplayName</key><string>RouterPilot</string>
	<key>CFBundleIdentifier</key><string>local.vanya.routerpilot</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>CFBundleShortVersionString</key><string>2.0.10</string>
	<!-- The interface is Russian: without this, dates and times follow
	     the system language and come out in English. -->
	<key>CFBundleDevelopmentRegion</key><string>ru</string>
	<key>CFBundleLocalizations</key><array><string>ru</string></array>
	<key>CFBundleExecutable</key><string>RouterPilot</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSPrincipalClass</key><string>NSApplication</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIconName</key><string>AppIcon</string>
	<key>NSLocalNetworkUsageDescription</key><string>RouterPilot подключается к роутеру в вашей локальной сети по SSH.</string>
</dict>
</plist>
EOF

if [ -f Resources/AppIcon.icns ]; then
	cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

SIGN_IDENTITY="${RP_SIGN_IDENTITY:-}"
if [ -n "$SIGN_IDENTITY" ]; then
	echo "signing with identity: $SIGN_IDENTITY"
else
	SIGN_IDENTITY="-"
	echo "WARNING: RP_SIGN_IDENTITY is not set; falling back to ad-hoc signing (-)." >&2
	echo "WARNING: Keychain password prompts will repeat on every rebuild. See README.md to configure a local signing certificate." >&2
fi

# Home Screen / desktop WidgetKit extension (same sources as iOS).
WIDGET_DD=.build/mac-widget
WIDGET_LOG=$(mktemp -t routerpilot-widget-build)
if xcodebuild -project Mac/RouterPilotWidget.xcodeproj -scheme RouterPilotWidget \
	-configuration Release -derivedDataPath "$WIDGET_DD" \
	-destination 'platform=macOS' build >"$WIDGET_LOG" 2>&1; then
	mkdir -p "$APP/Contents/PlugIns"
	cp -R "$WIDGET_DD/Build/Products/Release/RouterPilotWidget.appex" "$APP/Contents/PlugIns/"
	if [ "$SIGN_IDENTITY" = "-" ]; then
		codesign --force --sign "$SIGN_IDENTITY" --options runtime --entitlements Mac/RouterPilotWidget/RouterPilotWidget.entitlements \
			"$APP/Contents/PlugIns/RouterPilotWidget.appex" >/dev/null 2>&1 || true
	else
		codesign --force --sign "$SIGN_IDENTITY" --options runtime --entitlements Mac/RouterPilotWidget/RouterPilotWidget.entitlements \
			"$APP/Contents/PlugIns/RouterPilotWidget.appex"
	fi
else
	grep -E "error:" "$WIDGET_LOG" | cut -c1-300 | head -20 >&2 || true
	echo "warning: Mac widget extension failed to build; app packaged without it" >&2
fi
rm -f "$WIDGET_LOG"

# App Group so the Mac app shares the widget snapshot with the extension.
if [ -f Resources/RouterPilot.entitlements ]; then
	codesign --force --sign "$SIGN_IDENTITY" --options runtime --entitlements Resources/RouterPilot.entitlements "$APP"
else
	codesign --force --sign "$SIGN_IDENTITY" --options runtime "$APP"
fi
echo "built: $APP"
