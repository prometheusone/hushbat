import Foundation

/// A short first click waits for the double-click interval; a longer hold finishes on release.
public struct MiddleMouseGesture: Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case pressed(deadline: TimeInterval)
        case awaitingSecondClick(deadline: TimeInterval)
        case handsFreePressed
        case handsFree
        case awaitingRelease
    }
    public enum Mode: Equatable, Sendable { case inactive, held, handsFree }
    public enum Press: Equatable, Sendable { case start, consume, latch, finish }
    public enum Release: Equatable, Sendable {
        case passThrough, consume, finish
        case waitForSecondClick(deadline: TimeInterval, remaining: TimeInterval)
    }
    public private(set) var state: State = .idle
    public init() {}

    public var mode: Mode {
        switch state {
        case .pressed, .awaitingSecondClick: .held
        case .handsFreePressed, .handsFree: .handsFree
        case .idle, .awaitingRelease: .inactive
        }
    }
    public var ownsCapture: Bool { mode != .inactive }
    public var consumesDrag: Bool { state != .idle }

    /// Called only after the recording controller accepts a start.
    public mutating func begin(at time: TimeInterval, doubleClickInterval: TimeInterval) {
        guard state == .idle else { return }
        state = .pressed(deadline: time + doubleClickInterval)
    }

    public mutating func press(at time: TimeInterval) -> Press {
        switch state {
        case .idle: return .start
        case .awaitingSecondClick(let deadline):
            if time <= deadline {
                state = .handsFreePressed
                return .latch
            }
            // A delayed timer must not turn a late click into a double-click.
            state = .awaitingRelease
            return .finish
        case .handsFree:
            state = .awaitingRelease
            return .finish
        case .pressed, .handsFreePressed, .awaitingRelease:
            return .consume
        }
    }

    public mutating func release(at time: TimeInterval) -> Release {
        switch state {
        case .idle: return .passThrough
        case .pressed(let deadline):
            if time < deadline {
                state = .awaitingSecondClick(deadline: deadline)
                return .waitForSecondClick(deadline: deadline, remaining: deadline - time)
            }
            state = .idle
            return .finish
        case .handsFreePressed:
            state = .handsFree
            return .consume
        case .awaitingRelease:
            state = .idle
            return .consume
        case .awaitingSecondClick, .handsFree:
            return .consume
        }
    }

    /// Both the expected deadline and current state protect a newer recording from a stale timer.
    public mutating func expire(deadline: TimeInterval, at time: TimeInterval) -> Bool {
        guard state == .awaitingSecondClick(deadline: deadline), time >= deadline else { return false }
        state = .idle
        return true
    }

    /// Manual finish, Escape and the recording limit must retain ownership of a held button's up event.
    public mutating func endCapture() {
        switch state {
        case .pressed, .handsFreePressed, .awaitingRelease: state = .awaitingRelease
        case .idle, .awaitingSecondClick, .handsFree: state = .idle
        }
    }

    @discardableResult public mutating func reset() -> Bool {
        let owned = ownsCapture
        state = .idle
        return owned
    }
}
