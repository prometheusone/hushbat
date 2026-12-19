import Foundation

/// Why a dictation ended early. It decides what becomes of text that already reached disk.
public enum DictationInterruption: Equatable, Sendable {
    /// Escape or Cancel: the user threw this dictation away.
    case discarded
    /// LocalFlow is quitting: nothing more is inserted, but the user never rejected the words.
    case quitting

    public enum SavedText: Equatable, Sendable { case delete, keepCopied, keepUndelivered }

    /// A manual copy is the user's own delivery, so no later interruption can remove it.
    public func savedText(manuallyClaimed: Bool) -> SavedText {
        if manuallyClaimed { return .keepCopied }
        return self == .discarded ? .delete : .keepUndelivered
    }
}

/// One session owns capture, inference and insertion until it finishes or acknowledges cancellation.
public struct DictationLifecycle: Sendable {
    public enum State: Equatable, Sendable {
        case unavailable
        case loading
        case ready
        case preparing(UUID)
        case recording(UUID)
        case finishingCapture(UUID)
        case transcribing(UUID)
        case cleaning(UUID)
        case inserting(UUID)
        case cancelling(UUID)

        public var sessionID: UUID? {
            switch self {
            case .preparing(let id), .recording(let id), .finishingCapture(let id), .transcribing(let id), .cleaning(let id),
                 .inserting(let id), .cancelling(let id): id
            default: nil
            }
        }
    }

    public private(set) var state: State = .unavailable
    public enum Purpose: Sendable { case speech, keepClip }
    // Clip capture can begin before any recognizer has been installed.
    private var returnState: State = .unavailable
    /// Set only while `state` is `.cancelling`.
    public private(set) var interruption: DictationInterruption?
    public init() {}

    @discardableResult public mutating func beginLoading() -> Bool {
        guard state == .unavailable else { return false }
        state = .loading
        return true
    }

    public mutating func finishLoading(success: Bool) {
        guard state == .loading else { return }
        state = success ? .ready : .unavailable
    }

    public mutating func start(_ purpose: Purpose = .speech) -> UUID? {
        guard state == .ready || (purpose == .keepClip && state == .unavailable) else { return nil }
        returnState = state
        let id = UUID()
        state = .preparing(id)
        return id
    }

    @discardableResult public mutating func beginRecording(_ id: UUID) -> Bool {
        guard state == .preparing(id) else { return false }
        state = .recording(id)
        return true
    }

    @discardableResult public mutating func stopRecording(_ id: UUID) -> Bool {
        guard state == .preparing(id) || state == .recording(id) || state == .finishingCapture(id) else { return false }
        state = .transcribing(id)
        return true
    }

    @discardableResult public mutating func beginFinishingCapture(_ id: UUID) -> Bool {
        guard state == .preparing(id) || state == .recording(id) else { return false }
        state = .finishingCapture(id)
        return true
    }

    @discardableResult public mutating func beginCleanup(_ id: UUID) -> Bool {
        guard state == .transcribing(id) else { return false }
        state = .cleaning(id)
        return true
    }

    @discardableResult public mutating func beginInsertion(_ id: UUID) -> Bool {
        guard state == .transcribing(id) || state == .cleaning(id) else { return false }
        state = .inserting(id)
        return true
    }

    public mutating func cancel(_ interruption: DictationInterruption = .discarded) {
        switch state {
        case .preparing(let id), .recording(let id), .finishingCapture(let id), .transcribing(let id),
             .cleaning(let id), .inserting(let id):
            state = .cancelling(id)
            self.interruption = interruption
        default: break
        }
    }

    /// A cancelled inference must drain before another session may use the models.
    @discardableResult public mutating func finish(_ id: UUID) -> Bool {
        guard state.sessionID == id else { return false }
        state = returnState
        interruption = nil
        return true
    }
}
