import Foundation
import HomeServer

// The home server for browser tests. It is not part of either app. It never uses the Keychain, and it opens
// only a folder inside the temporary directory, so it can't reach a real home.
// Usage: HomeTestServer <existing folder> <port>
// HOME_TEST_OTHER_DEVICES=1 allows the prototype for other devices. The server still listens on 127.0.0.1 only.

func refuse(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(64)
}

let arguments = CommandLine.arguments
guard arguments.count == 3, let port = Int(arguments[2]), (1024...65535).contains(port), port != HomeServer.defaultPort else {
    refuse("Usage: HomeTestServer <existing folder> <port other than \(HomeServer.defaultPort)>")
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

// Synthetic and public. It protects nothing.
let server = try await HomeServer.open(folder: folder, key: Data(repeating: 3, count: 32), build: "test", port: port,
                                       otherDevices: ProcessInfo.processInfo.environment["HOME_TEST_OTHER_DEVICES"] == "1")
let entrance = try server.entrance().absoluteString
try await server.run {
    print("ready " + entrance)
    fflush(stdout)
}
