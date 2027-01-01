import Foundation

/// A problem that is safe to show in the browser. It never carries a key, a prompt or a provider's reply.
enum HomeError: LocalizedError, Equatable {
    case signIn, credentials, accessOff, childChat, childModel, childNotAllowed, childPaused, childHours, childDay, childAskedLately, keptChat, noChildAccounts, childrenOff, monthlyLimit, taskLimit, unknownTaskCost, wait(Int), notAllowed, notYours, notManager, setupDone, setupCode
    case invalid(String), missing(String), busy(String), unapproved(String), cancelled, questionsOff, storage
    /// The three for other devices.
    case device, deviceCode, macOnly

    var status: Int {
        switch self {
        case .signIn, .credentials: return 401
        case .notAllowed, .notYours, .notManager, .accessOff, .childChat, .childModel, .childNotAllowed, .childPaused, .childHours, .childDay, .keptChat, .noChildAccounts, .childrenOff, .monthlyLimit, .taskLimit, .setupCode: return 403
        case .wait, .childAskedLately: return 429
        case .setupDone, .busy, .unapproved, .cancelled, .questionsOff, .unknownTaskCost: return 409
        case .invalid: return 400
        case .missing: return 404
        case .device: return 401
        case .deviceCode, .macOnly: return 403
        case .storage: return 500
        }
    }

    var errorDescription: String? {
        switch self {
        case .signIn: return "Sign in to continue."
        case .credentials: return "That name and password don’t match."
        case .wait(let seconds): return "Too many attempts. Try again in \(seconds) seconds."
        case .accessOff: return "Your access is turned off. Ask the person who runs this home."
        case .childChat: return "This isn’t available for child accounts yet."
        case .childModel: return "You can’t use this model now. Ask a parent to choose one for you."
        case .childNotAllowed: return "Ask a parent about this question first."
        case .childPaused: return "A parent paused this for now."
        case .childHours: return "It isn’t time for this now. You can ask a parent for more time."
        case .childDay: return "That’s all for today. You can ask a parent for more time."
        case .childAskedLately: return "A parent answered a little while ago. You can ask again later."
        case .questionsOff: return "Scheduled questions are turned off in this home, so nothing was sent. An admin can turn them on in Features."
        case .childrenOff: return "Asking is turned off for now. A parent can turn it on again."
        case .noChildAccounts: return "Child accounts are turned off in this home. An admin can turn them on in Features."
        case .keptChat: return "Ask a parent to let you delete chats."
        case .monthlyLimit: return "This message could go over your limit for the month, so it wasn’t sent. Replies that are still arriving, or that stopped early, count at their full possible length. The person who runs this home can raise the limit."
        case .taskLimit: return "This run could go over the task’s limit for the month, so nothing was sent. Runs that stopped early count at their full possible length."
        case .unknownTaskCost: return "This task has a limit in money, but its model has no price in that currency, so the cost isn’t known and nothing was sent. An admin can enter the price."
        case .notAllowed: return "Only an admin can do this."
        case .notYours: return "Only the owner can do this."
        case .cancelled: return "You cancelled this run before it was sent."
        case .notManager: return "Only someone who manages this project can do this."
        case .setupDone: return "This home already has an owner. Sign in instead."
        case .setupCode: return "This setup link has expired. Open a new one from the localGPT Home app."
        case .device: return "This device isn’t set up for this home. Make a code for it on the Mac where Home runs."
        case .deviceCode: return "The code, name or password isn’t right, or the code has expired. Check them, or make a new code on the Mac."
        case .macOnly: return "This can only be done on the Mac where Home runs."
        case .invalid(let reason), .missing(let reason), .busy(let reason), .unapproved(let reason): return reason
        case .storage: return "The home server couldn’t save or read its data. Nothing else was changed."
        }
    }
}
