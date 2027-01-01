import ChatCore
import Foundation
import Hummingbird

/// Photos that someone asks about. The page makes each one a JPEG that models can use and takes out everything else a
/// camera wrote into the file, such as the place. A photo is part of its question: saved with it, and gone with its chat.
enum Photos {
    static let perQuestion = 4
    /// The newest ones of a chat go along with each question, so a long chat doesn't send all of them every time.
    static let perRequest = 8
    static let byteLimit = 1_500_000
    /// All of one person's.
    static let roomLimit = 1024 * 1024 * 1024
    /// What one is booked as until the provider has counted. A full-size one is about this much for the large providers.
    static let tokens = 3200
    /// A question's text and its photos, in base64.
    static let questionLimit = 1024 * 1024 + perQuestion * byteLimit * 3 / 2

    static func encodedSize(_ photos: [Message.ID: [Data]]) -> Int {
        photos.values.joined().reduce(0) { $0 + ($1.count + 2) / 3 * 4 }
    }

    static func checked(_ photos: [Data]) throws -> [Data] {
        guard photos.count <= perQuestion else { throw HomeError.invalid("A question can have up to \(perQuestion) photos.") }
        for photo in photos {
            guard photo.starts(with: [0xFF, 0xD8, 0xFF]) else { throw HomeError.invalid("One of these photos couldn’t be read. Take it out and try again.") }
            guard photo.count <= byteLimit else { throw HomeError.invalid("One of these photos is too large. Take it out and try again.") }
        }
        return photos
    }
}

extension ChatStore {
    /// By the ID of their question. Call it inside `locked`.
    func photoIDs(in chat: UUID) throws -> [Int: [UUID]] {
        let all = try db.rows("SELECT p.message_id, p.id FROM photo p JOIN message m ON m.id = p.message_id WHERE m.chat_id = ? ORDER BY p.message_id, p.place",
                              [.text(chat.uuidString)]) { ($0.int(0), try $0.uuid(1)) }
        return Dictionary(grouping: all, by: \.0).mapValues { $0.map(\.1) }
    }

    /// Call it inside the transaction that saves the question.
    func add(_ photos: [Data], to question: Int) throws {
        let used = try db.rows("SELECT coalesce(sum(length(bytes)), 0) FROM photo") { $0.int(0) }.first ?? 0
        guard photos.reduce(used, { $0 + $1.count }) <= Photos.roomLimit else {
            throw HomeError.busy("There’s no room for more photos in your chats. Delete chats with photos that you don’t need any more.")
        }
        for (place, photo) in photos.enumerated() {
            try db.execute("INSERT INTO photo VALUES (?, ?, ?, ?)", [.text(UUID().uuidString), .int(question), .int(place), .data(photo)])
        }
    }

    func photo(_ id: UUID) throws -> Data {
        let gone = HomeError.missing("This photo has been deleted.")
        let found = try db.locked {
            try db.rows("SELECT m.chat_id, p.bytes FROM photo p JOIN message m ON m.id = p.message_id WHERE p.id = ?", [.text(id.uuidString)]) { (try $0.uuid(0), $0.data(1)) }.first
        }
        guard let (chat, bytes) = found else { throw gone }
        // Not even that it exists, when it is in a project this person was taken out of.
        guard (try? self.chat(chat)) != nil else { throw gone }
        return bytes
    }

    /// The newest photos of earlier questions, at most `room` of them, for the messages that `history` made of the same chat.
    func photos(for history: [Message], of messages: [ChatMessage], room: Int) throws -> [Message.ID: [Data]] {
        var room = room, found: [Message.ID: [Data]] = [:]
        for (message, asked) in zip(history.filter { $0.role == "user" }, Self.answered(messages).map(\.question)).reversed() {
            guard let photos = asked.photos else { continue }
            guard photos.count <= room else { break }
            room -= photos.count
            found[message.id] = try photos.map(photo)
        }
        return found
    }
}

extension HomeServer {
    func addPhotos(to router: Router<BasicRequestContext>) {
        router.get("/api/photos/:id") { request, context in
            let bytes = try self.store.chats(of: try self.reader(request)).photo(try Self.id(context))
            return Response(status: .ok, headers: [.contentType: "image/jpeg"], body: .init(byteBuffer: ByteBuffer(bytes: bytes)))
        }
    }
}
