import Foundation
import HTTPTypes

/// What Home needs to know about a private network. Everything that protects Home is in Home itself, so another network
/// can take the place of this one by adding these few rules.
protocol HouseholdNetwork: Sendable {
    /// Saved with the settings, so it never changes.
    var id: String { get }
    var name: String { get }
    /// What to do before the address works, in a sentence or two. `local` is where this Home answers on the Mac. Stage beside it
    /// answers elsewhere, and a proxy that passes on to the wrong one leads to the wrong home.
    func note(local: String) -> String
    /// Throws when this address can't belong to the network. `host` is lowercase.
    func check(host: String) throws
    /// Whether the network says that a request came from the public internet.
    func isPublic(_ headers: HTTPFields) -> Bool
}

struct TailscaleNetwork: HouseholdNetwork {
    let id = "tailscale"
    let name = "Tailscale"
    func note(local: String) -> String {
        "Turn on Tailscale Serve for this Mac and let it pass on to \(local), then enter the address it shows, with its port if it has one. Don’t turn on Funnel, which is public."
    }

    func check(host: String) throws {
        // A machine, the household's network and ts.net.
        guard host.hasSuffix(".ts.net"), host.split(separator: ".").count >= 4 else {
            throw HomeError.invalid("A Tailscale address looks like https://home.example.ts.net.")
        }
    }

    /// Tailscale adds this to every request that came through Funnel, and removes one that a visitor made up.
    func isPublic(_ headers: HTTPFields) -> Bool { headers[.init("Tailscale-Funnel-Request")!] != nil }
}

/// Any other network whose proxy runs on this Mac.
struct OtherNetwork: HouseholdNetwork {
    let id = "other"
    let name = "Another private network"
    func note(local: String) -> String {
        "Its proxy must run on this Mac, use HTTPS, pass on to \(local) and keep the address the browser asked for. Home can’t check that the network is private."
    }

    func check(host: String) throws {
        guard !host.hasSuffix(".ts.net") else {
            throw HomeError.invalid("This is a Tailscale address. Choose Tailscale, so that Home can turn away its public requests.")
        }
    }

    func isPublic(_ headers: HTTPFields) -> Bool { false }
}

enum HouseholdNetworks {
    static let all: [any HouseholdNetwork] = [TailscaleNetwork(), OtherNetwork()]

    static func network(_ id: String) -> (any HouseholdNetwork)? { all.first { $0.id == id } }

    /// The address as browsers write it, such as `https://home.example.ts.net`. Only an exact name is accepted.
    static func address(_ text: String, on network: any HouseholdNetwork) throws -> String {
        let wrong = HomeError.invalid("Enter the full address, such as https://home.example.ts.net, with nothing after it.")
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 300, let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, ["", "/"].contains(parts.path),
              let host = parts.host?.lowercased() else { throw wrong }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let letters = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        // A last part with a letter rules out numeric addresses.
        guard labels.count > 1, labels.allSatisfy({ (1...63).contains($0.count) && $0.allSatisfy(letters.contains) }),
              labels.last?.contains(where: \.isLetter) == true, host != "localhost", !host.hasSuffix(".localhost"),
              parts.port.map({ (1...65535).contains($0) }) ?? true else { throw wrong }
        try network.check(host: host)
        // Browsers leave out the usual port.
        return "https://" + host + (parts.port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? "")
    }
}
