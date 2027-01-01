import Foundation
import HomeServer

// The home server for browser tests. It is not part of either app. It never uses the Keychain, and it opens
// only a folder inside the temporary directory, so it can't reach a real home.
// Usage: HomeTestServer <existing folder> <port> [desktop] [tasks]
// With "desktop" it also makes invented localGPT.app data in the folder, for moving it here.
// With "tasks" scheduled questions are on from the start, and with HOME_TEST_CHILDREN=1 child accounts. In the app both
// start off, and an admin turns them on in Features.
// HOME_TEST_SPEECH is what it hears in any recording that isn't silent. "setup:" before the words makes an admin get speech
// ready first. "mac" uses the Mac's own recognition, for scripts/test-speech.sh. Without it there is no speech.

func refuse(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(64)
}

let arguments = CommandLine.arguments
let extras = Set(arguments.dropFirst(3))
guard arguments.count >= 3, extras.isSubset(of: ["desktop", "tasks"]), let port = Int(arguments[2]), (1024...65535).contains(port), port != HomeServer.defaultPort else {
    refuse("Usage: HomeTestServer <existing folder> <port other than \(HomeServer.defaultPort)> [desktop] [tasks]")
}
// Links are followed first, or one could lead out of the temporary directory.
let folder = URL(fileURLWithPath: arguments[1]).resolvingSymlinksInPath().standardizedFileURL
let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
var isFolder: ObjCBool = false
guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue,
      folder.pathComponents.count > temporary.pathComponents.count,
      folder.pathComponents.starts(with: temporary.pathComponents) else {
    refuse("The folder must exist inside \(temporary.path).")
}

var desktop: DesktopAccess?
if extras.contains("desktop") {
    let sample = folder.appendingPathComponent("desktop-app")
    if !FileManager.default.fileExists(atPath: sample.path) { try DesktopSample.write(to: sample) }
    // Stands for macOS and the person who answers its question. The file says what they do, and without it they agree.
    let answer = folder.appendingPathComponent("desktop-answer")
    desktop = DesktopAccess(folder: sample) {
        while true {
            switch try? String(contentsOf: answer, encoding: .utf8) {
            case "wait": usleep(50_000)
            case "refuse": throw DesktopAccess.Refusal.refused
            case "missing": return nil
            default: return DesktopSample.key
            }
        }
    }
}

var features: Set<HomeFeature> = []
if extras.contains("tasks") { features.insert(.questions) }
if ProcessInfo.processInfo.environment["HOME_TEST_CHILDREN"] == "1" { features.insert(.children) }

// Synthetic and public. It protects nothing.
let server = try await HomeServer.open(folder: folder, key: Data(repeating: 3, count: 32), build: "test", port: port, desktop: desktop,
                                       features: features,
                                       edition: HomeEdition(bundle: ProcessInfo.processInfo.environment["HOME_TEST_STAGE"] == "1" ? HomeEdition.stageBundle : nil, version: "1.2.3"),
                                       secrets: MadeUpSecrets(),
                                       // Only a service that a test runs on this Mac.
                                       destinations: ConnectorDestinations { $0.host == "127.0.0.1" })
let heard = ProcessInfo.processInfo.environment["HOME_TEST_SPEECH"]
if heard != "mac" { await server.useSpeech(heard.map(MadeUpSpeech.init)) }
let entrance = try server.entrance().absoluteString
try await server.run {
    print("ready " + entrance)
    fflush(stdout)
}
