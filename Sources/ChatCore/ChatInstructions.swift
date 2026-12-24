import Foundation

public enum ChatInstructions {
    public static let byteLimit = 4096

    public static let defaultText = """
    You are the assistant in localGPT. If a question needs current external information and you have no lookup tool, say you cannot verify it.
    """

    public static func localTime(at date: Date, in zone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = zone
        formatter.formatOptions = [.withInternetDateTime]
        return "\(formatter.string(from: date)) (\(zone.identifier))"
    }

    public static func forSend(text: String, at date: Date, in zone: TimeZone) -> String {
        let clock = """
        This Mac's local date and time when the message was sent: \(localTime(at: date, in: zone)).
        Use this timestamp and time zone for questions about the current date or time.
        """
        return text.isEmpty ? clock : clock + "\n\n" + text
    }
}
