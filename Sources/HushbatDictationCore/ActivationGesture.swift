import Foundation

/// Owns the physical control accepted at start until its final up event. Desired
/// settings are consulted only in idle, so changing them cannot retarget a release.
public struct ActivationGesture: Sendable {
    public enum Input: Equatable, Sendable {
        case key(UInt16, KeyboardModifiers), mouse(Int)
    }
    public enum State: Equatable, Sendable {
        case idle
        case holding(ActivationBinding)
        case doubleClickPressed(ActivationBinding, deadline: TimeInterval, token: UUID)
        case waitingForDoubleClick(ActivationBinding, deadline: TimeInterval, token: UUID)
        case latchedPressed(ActivationBinding)
        case latched(ActivationBinding)
        case awaitingRelease(ActivationBinding)
    }
    public enum Press: Equatable, Sendable { case passThrough, consume, start(ActivationBinding), latch, finish }
    public enum Release: Equatable, Sendable {
        case passThrough, consume, finish
        case waitForSecondClick(deadline: TimeInterval, remaining: TimeInterval, token: UUID)
    }
    public private(set) var state: State = .idle
    public init() {}
    public var binding: ActivationBinding? {
        switch state {
        case .idle: nil
        case .holding(let binding), .doubleClickPressed(let binding, _, _), .waitingForDoubleClick(let binding, _, _),
             .latchedPressed(let binding), .latched(let binding), .awaitingRelease(let binding): binding
        }
    }
    public var kind: ActivationKind? {
        switch state {
        case .idle, .awaitingRelease: nil
        case .holding, .doubleClickPressed, .waitingForDoubleClick: .hold
        case .latchedPressed, .latched: .handsFree
        }
    }
    public var ownsCapture: Bool { kind != nil }
    public func owns(_ input: Input) -> Bool {
        guard let binding else { return false }
        switch (binding, input) {
        case (.keyboard(let key), .key(let code, _)): return key.chord.keyCode == code
        case (.mouse(let mouse), .mouse(let button)): return mouse.button == button
        default: return false
        }
    }
    /// A press of the owned control that the gesture swallows without acting on it:
    /// its own key repeat while held, or anything from it while its release is still
    /// awaited. It never reaches another app, so the user did nothing to the destination.
    public func absorbs(_ input: Input) -> Bool {
        guard owns(input) else { return false }
        switch state {
        case .holding, .doubleClickPressed, .latchedPressed, .awaitingRelease: return true
        case .idle, .waitingForDoubleClick, .latched: return false
        }
    }
    private func matches(_ binding: ActivationBinding, _ input: Input) -> Bool {
        switch (binding, input) {
        case (.keyboard(let key), .key(let code, let modifiers)): key.chord.keyCode == code && key.chord.modifiers == modifiers
        case (.mouse(let mouse), .mouse(let button)): mouse.button == button
        default: false
        }
    }
    public mutating func press(_ input: Input, at time: TimeInterval, configuration: ActivationConfiguration,
                               isRepeat: Bool = false, allowStart: Bool = true) -> Press {
        guard state != .idle else {
            guard allowStart, !isRepeat else { return .passThrough }
            if let keyboard = configuration.keyboard, matches(.keyboard(keyboard), input) { return .start(.keyboard(keyboard)) }
            if let mouse = configuration.mouse, matches(.mouse(mouse), input) { return .start(.mouse(mouse)) }
            return .passThrough
        }
        guard owns(input), let binding else { return .passThrough }
        switch state {
        case .waitingForDoubleClick(_, let deadline, _):
            if time <= deadline { state = .latchedPressed(binding); return .latch }
            state = .awaitingRelease(binding); return .finish
        case .latched:
            guard matches(binding, input) else { return .passThrough }
            guard !isRepeat else { return .consume }
            state = .awaitingRelease(binding); return .finish
        case .holding, .doubleClickPressed, .latchedPressed, .awaitingRelease: return .consume
        case .idle: return .passThrough
        }
    }
    /// The controller must accept the start before the gesture consumes events.
    public mutating func begin(_ binding: ActivationBinding, at time: TimeInterval, doubleClickInterval: TimeInterval) {
        guard state == .idle else { return }
        switch binding {
        case .keyboard(let keyboard): state = keyboard.behavior == .toggle ? .latchedPressed(binding) : .holding(binding)
        case .mouse(let mouse):
            switch mouse.behavior {
            case .hold: state = .holding(binding)
            case .toggle: state = .latchedPressed(binding)
            case .holdAndDoubleClick: state = .doubleClickPressed(binding, deadline: time + doubleClickInterval, token: UUID())
            }
        }
    }
    public mutating func release(_ input: Input, at time: TimeInterval) -> Release {
        guard owns(input), let binding else { return .passThrough }
        switch state {
        case .holding: state = .idle; return .finish
        case .doubleClickPressed(_, let deadline, let token):
            if time < deadline {
                state = .waitingForDoubleClick(binding, deadline: deadline, token: token)
                return .waitForSecondClick(deadline: deadline, remaining: deadline - time, token: token)
            }
            state = .idle; return .finish
        case .latchedPressed: state = .latched(binding); return .consume
        case .awaitingRelease: state = .idle; return .consume
        case .waitingForDoubleClick: return .consume
        // A latched keyboard may pass through the same typing key without the
        // activation modifiers. Its corresponding up must pass through too.
        case .latched: return .passThrough
        case .idle: return .passThrough
        }
    }
    public mutating func modifiersChanged(_ modifiers: KeyboardModifiers) -> Bool {
        guard case .holding(.keyboard(let keyboard)) = state,
              !modifiers.isSuperset(of: keyboard.chord.modifiers) else { return false }
        state = .awaitingRelease(.keyboard(keyboard))
        return true
    }
    public mutating func expire(token: UUID, at time: TimeInterval) -> Bool {
        guard case .waitingForDoubleClick(_, let deadline, let expected) = state, token == expected, time >= deadline else { return false }
        state = .idle; return true
    }
    public mutating func endCapture() {
        guard let binding else { return }
        switch state {
        case .holding, .doubleClickPressed, .latchedPressed, .awaitingRelease: state = .awaitingRelease(binding)
        case .idle, .waitingForDoubleClick, .latched: state = .idle
        }
    }
    /// macOS switched the event tap back on after dropping events, possibly including
    /// this control's release. Only a control that is still down may go on waiting
    /// for one; otherwise the next press would be consumed without starting anything.
    public mutating func resumeAfterMissedEvents(controlStillDown: Bool) {
        if controlStillDown { endCapture() } else { state = .idle }
    }
    @discardableResult public mutating func reset() -> Bool {
        let owned = ownsCapture
        state = .idle
        return owned
    }
}
