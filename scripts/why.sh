#!/bin/bash
# Temporary: registers many small services to learn when macOS loses the app's location, and what repairs it.
[[ "${GITHUB_ACTIONS:-}" == true ]] || exit 1
work="$PWD/.build/probe"; mkdir -p "$work"; cd "$work"
cat > main.swift <<'S'
import AppKit
import ServiceManagement
let id = Bundle.main.bundleIdentifier!, out = "/tmp/\(id).up"
switch CommandLine.arguments.dropFirst().first {
case "--serve": FileManager.default.createFile(atPath: out, contents: nil); while true { sleep(100) }
case "on": do { try SMAppService.agent(plistName: id + ".server.plist").register() } catch { print("on:", error) }; exit(0)
case "off":
    let done = DispatchSemaphore(value: 0)
    SMAppService.agent(plistName: id + ".server.plist").unregister { if let e = $0 { print("off:", e) }; done.signal() }
    done.wait(); exit(0)
default: NSApplication.shared.run()
}
S
swiftc -O main.swift -o probe || exit 1
ls="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
make() { # folder id
  app="$1/Probe $2.app"; id="com.localgpt.probe$2"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Library/LaunchAgents"
  cp probe "$app/Contents/MacOS/Probe $2"
  cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Probe $2</string><key>CFBundleIdentifier</key><string>$id</string><key>CFBundleName</key><string>Probe $2</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>LSMinimumSystemVersion</key><string>14.0</string></dict></plist>
P
  cat > "$app/Contents/Library/LaunchAgents/$id.server.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Label</key><string>$id.server</string><key>BundleProgram</key><string>Contents/MacOS/Probe $2</string><key>ProgramArguments</key><array><string>Probe</string><string>--serve</string></array><key>AssociatedBundleIdentifiers</key><string>$id</string><key>RunAtLoad</key><true/><key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict></dict></plist>
P
  codesign --force --sign - "$app" 2>/dev/null
  run="$app/Contents/MacOS/Probe $2"
}
up() { for _ in $(seq $(($1 * 2))); do [[ -e "/tmp/$id.up" ]] && return 0; sleep .5; done; return 1; }
try() { echo "  try $1"; rm -f "/tmp/$id.up"; }
for n in $(seq 60); do
  mode=$((n % 6)); folder="$work"
  [[ $mode == 4 ]] && folder=/Applications
  make "$folder" "$n"
  case $mode in
    0) name="shell, never opened"; "$run" on ;;
    1) name="opened first, then shell"; open "$app"; sleep 2; pkill -f "$run"; sleep 1; "$run" on ;;
    2) name="lsregister first, then shell"; "$ls" -f "$app"; "$run" on ;;
    3) name="registered by the opened app"; open "$app" --args on ;;
    4) name="registered by the opened app, in Applications"; open "$app" --args on ;;
    5) name="opened, app stays open, then shell"; open "$app"; sleep 2; "$run" on; pkill -xf "$run" ;;
  esac
  if up 5; then echo "RESULT good | $name"; "$run" off; continue; fi
  echo "RESULT BAD | $name | $n"
  fixed=""
  try "off and on"; "$run" off; sleep 1; "$run" on; up 5 && fixed="off and on"
  [[ -z "$fixed" ]] && { try "on again by the opened app"; "$run" off; sleep 1; open -n "$app" --args on; up 6 && fixed="opened app"; }
  [[ -z "$fixed" ]] && { try "lsregister"; "$run" off; "$ls" -f "$app"; sleep 1; "$run" on; up 5 && fixed="lsregister"; }
  [[ -z "$fixed" ]] && { try "signed again"; "$run" off; /usr/bin/plutil -replace CFBundleVersion -string 2 "$app/Contents/Info.plist"; codesign --force --sign - "$app" 2>/dev/null; "$run" on; up 5 && fixed="signed again"; }
  [[ -z "$fixed" ]] && { try "moved"; "$run" off; mv "$app" "$work/Moved $n.app"; app="$work/Moved $n.app"; run="$app/Contents/MacOS/Probe $n"; "$run" on; up 5 && fixed="moved"; }
  [[ -z "$fixed" ]] && { try "new Login Items process"; "$run" off; sudo killall backgroundtaskmanagementd; sleep 2; "$run" on; up 5 && fixed="new Login Items process"; }
  echo "  FIXED BY: ${fixed:-nothing}"
  sudo log show --last 2m --info --debug --style compact --predicate "process IN {\"backgroundtaskmanagementd\",\"smd\",\"lsd\"} AND eventMessage CONTAINS \"probe$n\"" | grep -v BTMConfig | cut -c1-420 | head -40
  "$run" off
done
