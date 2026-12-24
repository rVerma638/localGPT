#!/bin/bash
# Build a disposable copy of the app. Never load credentials or production history.
set -euo pipefail
unset NVIDIA_API_KEY OPENAI_API_KEY
cd "$(dirname "$0")/.."
work=$(mktemp -d /private/tmp/localgpt-offline.XXXXXXXX)
if [[ "${KEEP_PROBE:-0}" != 1 ]]; then
    trap 'cd / && rm -rf -- "$work"' EXIT
fi
echo "Synthetic workspace: $work"
cp -R Sources Tests Package.swift Package.resolved scripts "$work/"
cd "$work"
python3 -B - <<'PY'
from pathlib import Path
root = str(Path.cwd())
vault = Path('Sources/ChatCore/Vault.swift')
s = vault.read_text()
a = s.index('package struct LoginKeychain')
b = s.index('/// One owner',a)
s = s[:a] + '''package struct LoginKeychain: VaultSecrets {
    package init(service: String = "") {}
    package func read(_ account: String) throws -> Data? {
        account == "history" ? Data(repeating: 7, count: 32) : nil
    }
    package func add(_ data: Data, for account: String) throws { throw VaultError.invalidSecret }
    package func replace(_ data: Data?, for account: String) throws { throw VaultError.invalidSecret }
}

''' + s[b:]
a = s.index('        guard let base')
b = s.index('        try self.init(folder:',a)
s = s[:a] + '        let base = URL(fileURLWithPath: "' + root + '")\n' + s[b:]
vault.write_text(s)
p = Path('Sources/Desktop/BackgroundJob.swift')
s = p.read_text()
a,b = s.index('        let base = isolated'),s.index('        return base.appending')
p.write_text(s[:a] + '        let base = URL(fileURLWithPath: "' + root + '")\n' + s[b:])
p = Path('scripts/build-app.sh')
p.write_text(p.read_text().replace('com.localgpt.desktop','com.localgpt.offlineprobe').replace('localGPT.app','LocalGPTProbe.app'))
p = Path('Sources/Desktop/LocalGPT.swift')
p.write_text(p.read_text().replace('import SwiftUI', 'import SwiftUI\nimport Foundation').replace('        LocalGPT.main()', '''
        if CommandLine.arguments.contains("--submit-probe") {
            let chat = ChatModel()
            chat.draft = "Synthetic background test"
            chat.send()
            guard chat.busy, chat.job != nil, chat.error == nil else {
                print(chat.error ?? "Missing job")
                exit(1)
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--read-probe") {
            let chat = ChatModel()
            guard !chat.busy, chat.chats.count == 1, chat.selected?.messages.count == 2,
                  chat.selected?.messages.last?.text.contains("Synthetic background test") == true,
                  chat.error == nil, !chat.unsaved else {
                print(chat.error ?? "Expected one recovered reply")
                exit(1)
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--submit-digest-probe") {
            do {
                let chat = ChatModel()
                let selected = try KnowledgeSource(kind: .note, title: "Permit.md",
                    bytes: Data("# Permits\\n- [ ] Renew permit\\n- [x] Order cables".utf8))
                let decoy = try KnowledgeSource(kind: .note, title: "Decoy.md",
                    bytes: Data("- [ ] Synthetic decoy".utf8))
                try chat.saveSource(selected)
                try chat.saveSource(decoy)
                try chat.createDigest(name: "Permit digest", scope: [selected.id])
                guard let action = chat.digestActions.first else { exit(1) }
                let timing = ScheduleTiming.once(at: Date().addingTimeInterval(4), zoneID: "UTC")
                try chat.scheduleDigest(actionID: action.id, timing: timing)
                exit(0)
            } catch {
                print("Could not schedule the synthetic digest.")
                exit(1)
            }
        }
        if CommandLine.arguments.contains("--read-digest-probe") {
            do {
                let chat = ChatModel()
                guard let ticket = chat.digest,
                      let report = try ticket.reports().first, try ticket.reports().count == 1,
                      report.citations.map({ $0.resolve(in: chat.sources, scope: ticket.sourceIDs) })
                        == ["- [ ] Renew permit"],
                      report.citations.map({ $0.line }) == [2] else { exit(1) }
                guard ticket.nextRun(now: Date(), latest: report.due) == nil else { exit(1) }
                exit(0)
            } catch {
                print("Could not verify the synthetic digest.")
                exit(1)
            }
        }
        LocalGPT.main()'''))
PY
bash scripts/build-app.sh
app=".build/LocalGPTProbe.app/Contents/MacOS/localGPT"
"$app" --submit-probe
echo 'Submitting process exited'
test -z "$(find localGPT/Jobs -name receipt)"
for i in {1..45}; do
    if test -n "$(find localGPT/Jobs -name receipt)"; then break; fi
    sleep 0.25
done
test "$(find localGPT/Jobs -name receipt | wc -l)" -eq 1
if grep -rq 'Synthetic background test' localGPT; then exit 1; fi
echo 'One encrypted result appeared while desktop was absent'
"$app" --read-probe
"$app" --read-probe
test -z "$(find localGPT/Jobs -name receipt)"
echo 'Reopened twice with exactly one reply'

"$app" --submit-digest-probe
echo 'Scheduling process exited'
test -z "$(find localGPT/Digests -name '*.receipt')"
for i in {1..45}; do
    if test -n "$(find localGPT/Digests -name '*.receipt')"; then break; fi
    sleep 0.25
done
test "$(find localGPT/Digests -name '*.receipt' | wc -l)" -eq 1
if grep -rq 'Renew permit' localGPT; then exit 1; fi
echo 'One encrypted digest appeared while desktop was absent'
"$app" --read-digest-probe
"$app" --read-digest-probe
test "$(find localGPT/Digests -name '*.receipt' | wc -l)" -eq 1
echo 'Reopened twice with one digest and one correct citation'
