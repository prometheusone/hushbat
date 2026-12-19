import Foundation

/// All application termination routes share one drain, including repeated Quit.
public struct TerminationDrain: Sendable {
    public enum State: Equatable, Sendable { case active, draining(UUID), ready }
    public enum Request: Equatable, Sendable { case start(UUID), wait, terminate }
    public private(set) var state: State = .active
    public init() {}

    public mutating func request() -> Request {
        switch state {
        case .active:
            let id = UUID(); state = .draining(id); return .start(id)
        case .draining: return .wait
        case .ready: return .terminate
        }
    }

    /// A declined quit allows normal work again; a late callback cannot end it.
    @discardableResult public mutating func finish(_ id: UUID, approved: Bool) -> Bool {
        guard state == .draining(id) else { return false }
        state = approved ? .ready : .active
        return true
    }
}
