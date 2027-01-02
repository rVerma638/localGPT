import Foundation

public enum ChatInstructions {
    public static let byteLimit = 4096

    public static let defaultText = """
    You are the assistant in localGPT, a private app for one household. If a question needs current external information and you have no lookup tool, say you cannot verify it.
    """

    public static func localTime(at date: Date, in zone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone
        formatter.formatOptions = [.withInternetDateTime]
        return "\(formatter.string(from: date)) (\(zone.identifier))"
    }

    /// The home's come first and win. A project can add to them, but not replace them.
    public static func joined(home: String, project: String) -> String {
        guard !project.isEmpty else { return home }
        guard !home.isEmpty else { return project }
        return home + "\n\nInstructions for this project. Where they disagree with the ones above, follow the ones above.\n\n" + project
    }

    /// What a model can't know by itself. Without it, one that reads about an app on a Mac says that it runs there.
    public static func setting(model: String, provider: String, onThisMac: Bool, searches: Bool = false) -> String {
        "The app runs on this home’s Mac. You are the AI model \(model)"
            + (onThisMac ? ", which the app reaches at an address on that same Mac."
                : ". You don’t run on that Mac. The app sends the messages of this chat to you at the provider it lists as “\(provider)”.")
            + " You see only what is in this chat, not the Mac or its files. Say so if someone asks who or where you are, and don’t bring it up otherwise."
            + (searches ? " When a question needs current information, Home searches the web before you answer and puts what it found beside the question. You can’t search or open pages yourself. If something is missing, say that the person can ask Home to look it up." : "")
    }

    /// `setting` is left out by localGPT.app.
    public static func forSend(text: String, at date: Date, in zone: TimeZone, setting: String = "") -> String {
        let clock = """
        Local date and time of the person writing, when the message was sent: \(localTime(at: date, in: zone)).
        Use this timestamp and time zone for questions about the current date or time.
        """
        return [clock, setting, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
