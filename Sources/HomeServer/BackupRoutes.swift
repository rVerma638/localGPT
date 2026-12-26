import Foundation
import HTTPTypes
import Hummingbird

/// Backups for the owner, and restoring one on a Mac that has no owner yet.
extension HomeServer {
    private static let octets = "application/octet-stream"

    func owner(_ request: Request) throws -> Account {
        let account = try account(request)
        guard account.role == .owner else { throw HomeError.notYours }
        return account
    }

    /// A download can take minutes. Before each part it checks that the request still comes from the owner, and it stops
    /// if not, so the browser is left with an incomplete file that opens with no code.
    func send(_ backup: PreparedBackup, for request: Request, write: (Data) async throws -> Void) async throws {
        _ = try owner(request)
        try await write(backup.header)
        for file in backup.files {
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
                _ = try owner(request)
                try await write(data)
            }
        }
        // Copies are kept on disk until here.
        withExtendedLifetime(backup) {}
        try store.backupSent(by: try owner(request))
    }

    func addBackup(to router: Router<BasicRequestContext>) {
        struct State: Encodable {
            let hasCode: Bool
            let last: Date?
        }
        router.get("/api/backup") { request, _ in
            _ = try self.owner(request)
            let state = try self.store.backupState()
            return try Self.json(State(hasCode: state.hasCode, last: state.last))
        }

        struct CodeRequest: Decodable {
            let current: String
            let replace: Bool?
        }
        router.post("/api/backup/code") { request, _ in
            let form = try await Self.body(CodeRequest.self, request)
            let owner = try self.owner(request)
            let password = try await self.confirm(form.current, of: owner)
            return try Self.json(["code": try self.store.backupCode(for: owner.id, password: password, replace: form.replace ?? false)])
        }

        router.post("/api/backup") { request, _ in
            let owner = try self.owner(request)
            let backup = try self.store.prepareBackup(for: owner.id)
            return Response(status: .ok, headers: [.contentType: Self.octets, .contentLength: String(backup.size)], body: .init(contentLength: backup.size) { writer in
                try await self.send(backup, for: request) { try await writer.write(ByteBuffer(bytes: $0)) }
                try await writer.finish(nil)
            })
        }

        // The codes travel in headers, because the body is the file itself.
        router.post("/api/restore") { request, _ in
            guard try !self.store.hasOwner() else { throw HomeError.setupDone }
            try self.checkSetupCode(request.headers[.init("X-Setup-Code")!] ?? "")
            let code = request.headers[.init("X-Backup-Code")!] ?? ""
            let scratch = try HomeStore.scratchFolder(in: self.folder)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let upload = scratch.appendingPathComponent("upload")
            FileManager.default.createFile(atPath: upload.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let output = try FileHandle(forWritingTo: upload)
            defer { try? output.close() }
            var size = 0
            for try await part in request.body {
                size += part.readableBytes
                guard size <= HomeStore.backupLimit else { throw HomeError.invalid("This file is too large to be a backup.") }
                try output.write(contentsOf: Data(part.readableBytesView))
            }
            try self.replaceStore(with: upload, code: code)
            return Response(status: .noContent)
        }
    }
}
