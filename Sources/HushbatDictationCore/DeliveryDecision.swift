import Foundation

/// The user's manual claim is irreversible for this session, including across awaits.
public struct DeliveryDecision: Sendable {
    public enum State: Equatable, Sendable { case automaticPending, manualClaimed, inserting, resolved }
    public private(set) var state: State = .automaticPending
    public init() {}
    @discardableResult public mutating func claimManual() -> Bool {
        guard state == .automaticPending || state == .manualClaimed else { return false }
        state = .manualClaimed
        return true
    }
    @discardableResult public mutating func beginInsertion() -> Bool {
        guard state == .automaticPending else { return false }
        state = .inserting
        return true
    }
    public mutating func resolve() { if state == .inserting { state = .resolved } }
}
