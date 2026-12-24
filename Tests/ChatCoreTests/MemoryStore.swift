import ChatCore
import Foundation
@testable import Desktop

final class MemoryStore: ChatStorage {
    var data: Data?
    var fail = false
    var nvidia: String?
    var denyNvidia = false
    func nvidiaKey() throws -> String? {
        if denyNvidia { throw CocoaError(.fileReadNoPermission) }
        return nvidia
    }
    func setNvidiaKey(_ key: String?) throws { nvidia = key }
    var key: String?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws {
        if fail { throw CocoaError(.fileWriteOutOfSpace) }
        self.data = data
    }
    func apiKey() throws -> String? { key }
    func setAPIKey(_ key: String?) throws { self.key = key }
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var libraryFile: URL { folder.appendingPathComponent("library.v1.db") }

    func library(create: Bool) throws -> Library? {
        guard create || FileManager.default.fileExists(atPath: libraryFile.path) else { return nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Library(file: libraryFile, key: Data(repeating: 5, count: 32))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}
