#!/bin/bash
# Build localGPT Home, the family server. It keeps its own data and never touches localGPT.app.
# With --stage it builds localGPT Home Stage, a second app for trying a new version, with its own data, key and address.
set -euo pipefail
cd "$(dirname "$0")/.."
name="localGPT Home" bundle="com.localgpt.home"
case "${1:-}" in
    "") ;;
    --stage) name="localGPT Home Stage" bundle="com.localgpt.home.stage" ;;
    *) echo "Use no option, or --stage." >&2; exit 1 ;;
esac
number="$(cat VERSION)"
[[ "$number" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "VERSION must hold a number such as 0.2.0." >&2; exit 1; }
# Only the unchanged commit that carries the version's tag is that release.
version="$number-dev"
if commit="$(git rev-parse --short=8 HEAD 2>/dev/null)"; then
    changed=""
    if [[ -n "$(git --no-optional-locks status --porcelain --untracked-files=no)" ]]; then changed=", changed"; fi
    if [[ -z "$changed" && "$(git rev-parse -q --verify "refs/tags/v$number^{commit}" || true)" == "$(git rev-parse HEAD)" ]]; then
        version="$number"
    else
        version="$number-dev ($commit$changed)"
    fi
fi
swift build -c release --product HomeApp
bin="$(swift build -c release --show-bin-path)"
app="$PWD/.build/$name.app"
rm -rf "$app" .build/Icon.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" .build/Icon.iconset
swift scripts/Icon.swift .build/Icon.iconset
iconutil -c icns .build/Icon.iconset -o "$app/Contents/Resources/Icon.icns"
install -m 755 "$bin/HomeApp" "$app/Contents/MacOS/$name"
# The encrypted database engine ships as a framework inside the app.
ditto "$bin/SQLCipher.framework" "$app/Contents/Frameworks/SQLCipher.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/$name"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleIconFile</key><string>Icon.icns</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>$number</string>
<key>HomeVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSSpeechRecognitionUsageDescription</key><string>Home writes down what you say to it in the browser. This Mac does it, and nothing is sent to Apple.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/Frameworks/SQLCipher.framework"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
echo "$app, version $version"
