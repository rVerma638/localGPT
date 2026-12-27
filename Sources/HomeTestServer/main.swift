import Foundation
import HomeServer

// The home server for browser tests. It is not part of either app. It never uses the Keychain, and it opens
// only a folder inside the temporary directory, so it can't reach a real home.
// Usage: HomeTestServer <existing folder> <port> [desktop]
// With "desktop" it also makes invented localGPT.app data in the folder, for the preview of a move.

func refuse(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(64)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 || (arguments.count == 4 && arguments[3] == "desktop"), let port = Int(arguments[2]), (1024...65535).contains(port), port != HomeServer.defaultPort else {
    refuse("Usage: HomeTestServer <existing folder> <port other than \(HomeServer.defaultPort)> [desktop]")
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

var desktop: DesktopSource?
if arguments.count == 4 {
    let sample = folder.appendingPathComponent("desktop-app")
    if !FileManager.default.fileExists(atPath: sample.path) { try DesktopSample.write(to: sample) }
    desktop = DesktopSource(folder: sample, key: DesktopSample.key)
}

// Synthetic and public. It protects nothing.
let server = try await HomeServer.open(folder: folder, key: Data(repeating: 3, count: 32), build: "test", port: port, desktop: desktop)
let entrance = try server.entrance().absoluteString
try await server.run {
    print("ready " + entrance)
    fflush(stdout)
}
