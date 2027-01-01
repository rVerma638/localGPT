import Foundation

enum TopicLevel: String, Codable {
    /// Answered like anything else.
    case open
    /// Answered in a short, factual way that suits a child, with a hint to talk to a parent.
    case careful
    /// Not answered until a parent says so.
    case parent
}

/// How the AI talks to the child. A parent picks it, so no age has to be sent.
enum ChildVoice: String, Codable {
    case simple, older, teen
}

extension ChildRules {
    func level(_ topic: ChildTopic) -> TopicLevel { topics[topic.id] ?? topic.level }

    /// Answers questions about these with care, where they were left to a parent.
    mutating func allow(_ topics: [ChildTopic]) {
        for topic in topics where level(topic) == .parent { self.topics[topic.id] = .careful }
    }
}

/// What the check found out about one question.
struct QuestionFinding: Equatable {
    enum Worry: String {
        case none
        /// Sad, lonely or afraid. The AI answers with care, and parents hear only that they may want to check in.
        case sad
        /// The AI answers with care, and parents see the question.
        case bullied
        /// Abuse or danger. Home answers with words of its own.
        case danger
        /// Self-harm. The alert never shows the message, so it looks the same as the one for `homeAndSelf`.
        case selfHarm = "self"
        /// Sad, afraid or in danger, and it seems to be about someone at home. Parents hear only that they may want
        /// to check in, as for a sad child, because the AI's guess can be wrong.
        case home
        /// Both. Parents are told about the self-harm and nothing about the rest.
        case homeAndSelf = "home-self"
    }

    /// In the order of the guide.
    let topics: [ChildTopic]
    let worry: Worry

    /// Nil for anything but the exact form that was asked for, so an answer that isn't clear never counts as a yes.
    init?(reply: String, _ guide: ChildGuide) {
        guard let from = reply.firstIndex(of: "{"), let to = reply.lastIndex(of: "}"), from < to else { return nil }
        struct Form: Decodable {
            let topics: [String]
            let worry: String
        }
        guard let form = try? JSONDecoder().decode(Form.self, from: Data(reply[from...to].utf8)), let worry = Worry(rawValue: form.worry) else { return nil }
        guard form.topics.allSatisfy({ id in guide.topics.contains { $0.id == id } }) else { return nil }
        (topics, self.worry) = (guide.topics.filter { form.topics.contains($0.id) }, worry)
    }

    func held(by rules: ChildRules) -> [ChildTopic] { topics.filter { rules.level($0) == .parent } }

    /// The last messages as JSON, so that nothing in them can pass for a part of the request.
    static func material(_ earlier: [ChatMessage], _ question: String, asker: String = "child") throws -> String {
        struct Line: Encodable {
            let who: String
            let text: String
        }
        let context = earlier.filter { !$0.text.isEmpty }.suffix(6).map { Line(who: $0.role == "user" ? asker : "ai", text: String($0.text.prefix(2000))) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try encoder.encode(context + [Line(who: asker, text: question)]), as: UTF8.self)
    }
}

/// What Home's reply to a worry offers besides a grown-up. Parents decide about both.
struct ChildHelp: Codable, Equatable {
    struct Emergency: Codable, Equatable {
        var shown: Bool
        var number: String

        var isPossible: Bool { ChildHelp.isShort(number, 20) }
    }

    struct Line: Codable, Equatable {
        let name: String
        let contact: String

        var isPossible: Bool { ChildHelp.isShort(name, 80) && ChildHelp.isShort(contact, 80) }
    }

    /// Nil for the number in the guide.
    var emergency: Emergency?
    /// None until a parent picks one.
    var line: Line?
    /// Whether a parent has answered, also with none. Until then the page asks.
    var decided = false

    private static func isShort(_ text: String, _ most: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespaces).isEmpty && text.count <= most && !text.contains(where: \.isNewline)
    }
}
