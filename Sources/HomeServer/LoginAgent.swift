import Foundation

/// The file that has macOS start the home server at login. It names the app's program by its full path.
public enum LoginAgent {
    public static let label = "com.localgpt.home.server"

    public static func contents(program: String, argument: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "Label": label,
            "ProgramArguments": [program, argument],
            "AssociatedBundleIdentifiers": "com.localgpt.home",
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "ExitTimeOut": 20,
            "ProcessType": "Interactive"
        ] as [String: Any], format: .xml, options: 0)
    }

    /// Whether the running service can stay as it is. After the app was moved the service goes on running from its new
    /// place with the same build, but the file still names the old one, so macOS couldn't start it at the next login.
    public static func isCurrent(running: String?, build: String, program: String?, file: URL) -> Bool {
        guard running == build, let program, let data = try? Data(contentsOf: file),
              let agent = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return (agent["ProgramArguments"] as? [String])?.first == program
    }
}
