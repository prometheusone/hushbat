/// Keeps ownership of Space until its physical key-up, even if a modifier was released first.
public struct HoldGesture: Sendable {
    public enum State: Equatable, Sendable { case released, recording, awaitingSpaceRelease }
    public enum Release: Equatable, Sendable { case finishRecording, consumeOnly, passThrough }
    public private(set) var state: State = .released
    public init() {}
    public var consumesSpace: Bool { state != .released }

    public mutating func begin() { state = .recording }

    @discardableResult public mutating func releaseModifiers() -> Bool {
        guard state == .recording else { return false }
        state = .awaitingSpaceRelease
        return true
    }

    public mutating func releaseSpace() -> Release {
        let previous = state
        state = .released
        switch previous {
        case .recording: return .finishRecording
        case .awaitingSpaceRelease: return .consumeOnly
        case .released: return .passThrough
        }
    }

    public mutating func cancelCapture() {
        if state == .recording { state = .awaitingSpaceRelease }
    }

    /// Removing an event tap must also stop any microphone capture it owns.
    @discardableResult public mutating func reset() -> Bool {
        let wasRecording = state == .recording
        state = .released
        return wasRecording
    }
}
