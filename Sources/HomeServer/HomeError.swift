import Foundation

/// A problem that is safe to show in the browser. It never carries a key, a prompt or a provider's reply.
enum HomeError: LocalizedError, Equatable {
    case signIn, credentials, wait(Int), notAllowed, setupDone, setupCode
    case invalid(String), missing(String), busy(String), storage

    var status: Int {
        switch self {
        case .signIn, .credentials: return 401
        case .notAllowed, .setupCode: return 403
        case .wait: return 429
        case .setupDone, .busy: return 409
        case .invalid: return 400
        case .missing: return 404
        case .storage: return 500
        }
    }

    var errorDescription: String? {
        switch self {
        case .signIn: return "Sign in to continue."
        case .credentials: return "That name and password don’t match."
        case .wait(let seconds): return "Too many attempts. Try again in \(seconds) seconds."
        case .notAllowed: return "Only an admin can do this."
        case .setupDone: return "This home already has an owner. Sign in instead."
        case .setupCode: return "This setup link has expired. Open a new one from the localGPT Home app."
        case .invalid(let reason), .missing(let reason), .busy(let reason): return reason
        case .storage: return "The home server couldn’t save or read its data. Nothing else was changed."
        }
    }
}
