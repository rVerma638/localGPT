import Foundation

/// Which localGPT Home this is: the household's own, or Stage, a second app for trying a new version beside it.
/// Everything the two could share is named here, so neither ever opens the other's data, key, address or service.
public struct HomeEdition: Equatable, Sendable {
    public static let stageBundle = "com.localgpt.home.stage"

    public let isStage: Bool
    /// As scripts/build-home.sh wrote it, such as "0.2.0", or "0.2.0-dev (65e42818)" for a build that isn't a release.
    public let version: String

    /// Only the exact identifier makes a Stage. The build script gives it to no other app.
    public init(bundle: String? = nil, version: String? = nil) {
        isStage = bundle == Self.stageBundle
        self.version = version ?? ""
    }

    /// Also the name of the app and of its data folder.
    public var name: String { isStage ? "localGPT Home Stage" : "localGPT Home" }
    public var bundle: String { isStage ? Self.stageBundle : "com.localgpt.home" }
    public var port: Int { isStage ? 8471 : HomeServer.defaultPort }
    public var keychainService: String { isStage ? "localGPT.home.stage.v1" : "localGPT.home.v1" }
    public var agentLabel: String { bundle + ".server" }
}
