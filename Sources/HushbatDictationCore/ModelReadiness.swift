import Foundation

/// A capability may be unavailable without preventing the other local models from working.
public enum ModelReadiness: Equatable, Sendable {
    case notLoaded
    case loading
    case ready
    case repairRequired(String)
    case unavailable(String)

    public var isReady: Bool { self == .ready }

    public var requiresRepair: Bool {
        if case .repairRequired = self { return true }
        return false
    }

    public var message: String? {
        switch self {
        case .repairRequired(let reason), .unavailable(let reason): reason
        case .notLoaded: "The local model has not been loaded."
        case .loading: "The local model is loading."
        case .ready: nil
        }
    }
}
