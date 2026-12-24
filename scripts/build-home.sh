#!/bin/bash
# Build localGPT Home, the family server. It keeps its own data and never touches localGPT.app.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product HomeApp
bin="$(swift build -c release --show-bin-path)"
app="$PWD/.build/localGPT Home.app"
rm -rf "$app" .build/Icon.iconset
mkdir -p "$app/Contents/Library/LaunchAgents" "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" .build/Icon.iconset
swift scripts/Icon.swift .build/Icon.iconset
iconutil -c icns .build/Icon.iconset -o "$app/Contents/Resources/Icon.icns"
install -m 755 "$bin/HomeApp" "$app/Contents/MacOS/localGPT Home"
# The encrypted database engine ships as a framework inside the app.
ditto "$bin/SQLCipher.framework" "$app/Contents/Frameworks/SQLCipher.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/localGPT Home"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>localGPT Home</string>
<key>CFBundleIdentifier</key><string>com.localgpt.home</string>
<key>CFBundleIconFile</key><string>Icon.icns</string>
<key>CFBundleName</key><string>localGPT Home</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
# The background service. It is the same program, started by macOS once the owner turns it on in the app.
cat > "$app/Contents/Library/LaunchAgents/com.localgpt.home.server.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.localgpt.home.server</string>
<key>BundleProgram</key><string>Contents/MacOS/localGPT Home</string>
<key>ProgramArguments</key><array><string>localGPT Home</string><string>--serve</string></array>
<key>AssociatedBundleIdentifiers</key><string>com.localgpt.home</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ThrottleInterval</key><integer>10</integer>
<key>ExitTimeOut</key><integer>20</integer>
<key>ProcessType</key><string>Interactive</string>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Library/LaunchAgents/com.localgpt.home.server.plist"
codesign --force --sign - "$app/Contents/Frameworks/SQLCipher.framework"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
echo "$app"
