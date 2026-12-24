#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Desktop
bin="$(swift build -c release --show-bin-path)"
app="$PWD/.build/localGPT.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
mkdir -p .build/Icon.iconset
swift scripts/Icon.swift .build/Icon.iconset
iconutil -c icns .build/Icon.iconset -o "$app/Contents/Resources/Icon.icns"
install -m 755 "$bin/Desktop" "$app/Contents/MacOS/localGPT"
# The encrypted database engine ships as a framework inside the app.
rm -rf "$app/Contents/Frameworks"
mkdir -p "$app/Contents/Frameworks"
ditto "$bin/SQLCipher.framework" "$app/Contents/Frameworks/SQLCipher.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/localGPT"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>localGPT</string>
<key>CFBundleIdentifier</key><string>com.localgpt.desktop</string>
<key>CFBundleIconFile</key><string>Icon.icns</string>
<key>CFBundleName</key><string>localGPT</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/Frameworks/SQLCipher.framework"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
echo "$app"
