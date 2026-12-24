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
case "cycle":
    // Registers, and if it is not launched repairs it in this same process, or leaves that to the caller.
    let kind = CommandLine.arguments[2]
    func up(_ s: Int) -> Bool { for _ in 0..<(s * 4) { if access(out, F_OK) == 0 { return true }; usleep(250_000) }; return false }
    func fresh() -> SMAppService { SMAppService.agent(plistName: id + ".server.plist") }
    func off(_ a: SMAppService) { let d = DispatchSemaphore(value: 0); a.unregister { _ in d.signal() }; d.wait(); sleep(1) }
    if kind == "announced" { print("announce", LSRegisterURL(Bundle.main.bundleURL as CFURL, true)) }
    let a = fresh()
    do { try a.register() } catch { print("register:", error) }
    if up(5) { print("RESULT good | \(kind)"); exit(0) }
    print("RESULT BAD | \(kind)")
    if kind == "outside" { exit(3) }
    for round in 1...2 {
        off(a)
        if kind == "announce again" { print(LSRegisterURL(Bundle.main.bundleURL as CFURL, true)) }
        do { try (kind == "new object" ? fresh() : a).register() } catch { print("register:", error) }
        if up(6) { print("REPAIRED | \(kind) | round \(round)"); exit(0) }
    }
    print("NOT REPAIRED | \(kind)"); exit(3)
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
kinds=("announced" "same object" "announced" "new object" "announced" "announce again" "announced" "outside")
for n in $(seq 160); do
  kind="${kinds[$((n % 8))]}"
  make "$work" "$n"
  "$run" cycle "$kind"; code=$?
  if [[ $code == 3 ]]; then
    "$run" off; sleep 1; "$run" on; up 6 && echo "THEN REPAIRED by a new process | $kind" || echo "THEN NOT REPAIRED by a new process | $kind"
  fi
  "$run" off; pkill -f "$run"
done
