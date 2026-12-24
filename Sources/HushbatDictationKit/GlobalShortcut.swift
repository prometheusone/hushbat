import AppKit
import ApplicationServices
import Carbon
import AVFoundation
import HushbatDictationCore
import os

/// Advanced by any input that could move focus or edit the destination. Pointer
/// activity is counted on its own thread, so reads and writes take a lock.
final class InteractionRevision: Sendable {
    private struct Log: Sendable {
        var count: UInt64 = 0
        var recent = [InteractionKind?](repeating: nil, count: 16)
    }
    private let log = OSAllocatedUnfairLock(initialState: Log())
    var current: UInt64 { log.withLock { $0.count } }
    func advance(_ kind: InteractionKind) {
        log.withLock { $0.count &+= 1; $0.recent[Int($0.count % 16)] = kind }
    }
    /// The first interaction after `baseline`, while it is still among the last 16.
    func first(after baseline: UInt64) -> InteractionKind? {
        log.withLock { log in
            let wanted = baseline &+ 1
            guard log.count >= wanted, log.count - wanted < 16 else { return nil }
            return log.recent[Int(wanted % 16)]
        }
    }
}

/// What advanced the interaction revision, kept so a skipped paste can say why.
public enum InteractionKind: Sendable {
    case key, click, drag, monitoringInterrupted, monitoringRestarted, personLeft
    public var label: String {
        switch self {
        case .key: "a key press"
        case .click: "a mouse click"
        case .drag: "a mouse drag"
        case .monitoringInterrupted: "macOS paused \(LocalFlowProfile.displayName)'s input monitoring"
        case .monitoringRestarted: "\(LocalFlowProfile.displayName)'s input monitoring restarted"
        case .personLeft: "the Mac being locked, going to sleep or changing user"
        }
    }
}

/// Clicks and drags only advance the interaction revision. They have their own tap
/// and thread so that pointer input for the whole system never waits on LocalFlow's
/// main run loop. It stays an active tap, like the gesture tap, so it needs no
/// permission beyond the one LocalFlow already holds. Scrolling is not counted: it
/// neither moves focus nor edits text, and releasing a wheel button nudges the wheel.
private final class PointerActivityTap: Sendable {
    private struct Ports { var tap: CFMachPort?; var runLoop: CFRunLoop? }
    private let ports = OSAllocatedUnfairLock(uncheckedState: Ports())
    private let revision: InteractionRevision

    init(revision: InteractionRevision) { self.revision = revision }

    func start() -> Bool {
        let events: [CGEventType] = [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged]
        let mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, pointer in
                guard let pointer else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<PointerActivityTap>.fromOpaque(pointer).takeUnretainedValue()
                switch type {
                // A disabled tap missed activity, which also invalidates a captured baseline.
                case .tapDisabledByTimeout, .tapDisabledByUserInput:
                    owner.revision.advance(.monitoringInterrupted)
                    // Without permission the shortcut's own tap ends monitoring for both.
                    if AXIsProcessTrusted() { owner.enable() }
                case .leftMouseDown, .rightMouseDown: owner.revision.advance(.click)
                default: owner.revision.advance(.drag)
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        ports.withLockUnchecked { $0.tap = tap }
        // The thread retains this object, so the callback's unretained pointer stays valid.
        let thread = Thread { [self] in
            let runLoop = CFRunLoopGetCurrent()
            let tap = ports.withLockUnchecked { ports -> CFMachPort? in
                ports.runLoop = runLoop
                return ports.tap
            }
            // stop() may already have run; never start a loop that nothing would end.
            guard let tap, CFMachPortIsValid(tap) else { return }
            CFRunLoopAddSource(runLoop, CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "LocalFlow pointer activity"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    func stop() {
        let current = ports.withLockUnchecked { ports -> Ports in
            defer { ports.tap = nil }
            return ports
        }
        if let tap = current.tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        // A stop issued before the loop starts makes that run return immediately.
        if let runLoop = current.runLoop { CFRunLoopStop(runLoop) }
    }

    private func enable() {
        if let tap = ports.withLockUnchecked({ $0.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
    }
}

@MainActor
public final class GlobalShortcut {
    private var gesture = ActivationGesture()
    private var doubleClickTask: Task<Void, Never>?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let revision = InteractionRevision()
    private var pointerTap: PointerActivityTap?
    private enum Recorder {
        case idle
        case recording((Result<KeyboardChord, ActivationConfigurationError>) -> Void)
        case recordingMouse((Result<Int, ActivationConfigurationError>) -> Void)
        case awaitingRelease(UInt16)
        case awaitingMouseRelease(Int)
    }
    private var recorder: Recorder = .idle
    /// The control whose press was refused and swallowed. Its repeats, drags and release
    /// are swallowed too, so the app in front never sees half a click or half a key press.
    private enum Refused: Equatable {
        case button(Int)
        case key(UInt16)
    }
    private var refused: Refused?

    /// Desired configuration. An accepted gesture retains its own immutable binding.
    public var configuration: ActivationConfiguration = .default
    /// Legacy adapter; new callers persist ActivationConfiguration directly.
    public var shortcut: HoldShortcut {
        get { HoldShortcut.allCases.first { configuration.keyboard?.chord == KeyboardChord(legacy: $0) } ?? .controlOptionSpace }
        set { configuration = ActivationConfiguration(keyboard: KeyboardBinding(chord: KeyboardChord(legacy: newValue)), mouse: configuration.mouse) }
    }
    /// What the app did with a press of the dictation control.
    public enum PressAnswer: Sendable {
        /// A dictation began. The control belongs to it until release.
        case started
        /// Nothing began and the app told the person why. The press is swallowed with its
        /// release, so the app in front does not act on it (iTerm pastes on a middle click).
        case refused
        /// Not a press to answer here. The event goes on to the app in front.
        case passed
    }
    public var onPress: (() -> PressAnswer)?
    public var onRelease: (() -> Void)?
    /// Physical input time is diagnostic; audio stop acceptance determines the cutoff.
    public var onReleaseAt: ((UInt64?) -> Void)?
    public var onCancel: (() -> Bool)?
    /// macOS stopped passing on input while the control owned a recording. Its release may
    /// have been missed, and so may anything typed since. Without a handler it is cancelled.
    public var onMonitoringLost: (() -> Void)?
    /// Monitoring ended because the Accessibility permission is gone.
    public var onPermissionLost: (() -> Void)?
    /// Replaced by tests, which run without the permission.
    var isTrusted: () -> Bool = { AXIsProcessTrusted() }
    public var onMouseModeChanged: ((MiddleMouseGesture.Mode) -> Void)?
    public var onActivationAccepted: ((ActivationKind) -> Void)?
    /// A start refused because the app in front (or an unnamed process) holds secure input.
    public var onSecureInputRefusal: ((_ title: String, _ detail: String) -> Void)?
    public var isRecordingShortcut: Bool { if case .recording = recorder { true } else { false } }
    public var isRecordingMouse: Bool { if case .recordingMouse = recorder { true } else { false } }

    /// Paste events stamped by LocalFlow must not look like a user editing the destination.
    public static let syntheticEventUserData: Int64 = 0x4C4F43414C464C4F
    public var interactionRevision: UInt64 { revision.current }
    /// Nobody is at the Mac any more. A paste that is being prepared stops at its next check.
    public func personLeft() { revision.advance(.personLeft) }
    /// The first thing that advanced the revision after `baseline`, if still known.
    public func interaction(after baseline: UInt64) -> InteractionKind? { revision.first(after: baseline) }

    public init() {}

    public func beginShortcutRecording(completion: @escaping (Result<KeyboardChord, ActivationConfigurationError>) -> Void) {
        switch recorder {
        case .awaitingRelease, .awaitingMouseRelease: completion(.failure(.releasePreviousKey)); return
        default: break
        }
        cancelShortcutRecording()
        recorder = .recording(completion)
    }

    public func beginMouseRecording(completion: @escaping (Result<Int, ActivationConfigurationError>) -> Void) {
        switch recorder {
        case .awaitingRelease, .awaitingMouseRelease: completion(.failure(.releasePreviousKey)); return
        default: break
        }
        cancelShortcutRecording()
        recorder = .recordingMouse(completion)
    }

    /// Cancels either recorder while retaining any already-consumed down's up event.
    public func cancelShortcutRecording() {
        let previous = recorder
        switch previous {
        case .recording(let completion): recorder = .idle; completion(.failure(.cancelled))
        case .recordingMouse(let completion): recorder = .idle; completion(.failure(.cancelled))
        case .idle, .awaitingRelease, .awaitingMouseRelease: break
        }
    }

    public func install() -> Bool {
        guard isTrusted() else { stop(); return false }
        if tap != nil { return true }
        // Only events that can drive a gesture are filtered on the main run loop.
        let events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
        let mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, pointer in
                guard let pointer else { return Unmanaged.passUnretained(event) }
                let suppressed = MainActor.assumeIsolated {
                    let owner = Unmanaged<GlobalShortcut>.fromOpaque(pointer).takeUnretainedValue()
                    return owner.handle(type, event) == nil
                }
                return suppressed ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        let pointerTap = PointerActivityTap(revision: revision)
        guard pointerTap.start() else { CFMachPortInvalidate(tap); return false }
        self.pointerTap = pointerTap
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        revision.advance(.monitoringRestarted)
        return true
    }

    public func stop() {
        revision.advance(.monitoringRestarted)
        pointerTap?.stop(); pointerTap = nil
        refused = nil
        let owned = gesture.reset()
        doubleClickTask?.cancel(); doubleClickTask = nil
        cancelShortcutRecording()
        recorder = .idle
        notifyMode()
        if owned { loseMonitoring() }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
    }

    private func loseMonitoring() {
        if let onMonitoringLost { onMonitoringLost() } else { _ = onCancel?() }
    }

    public func recordingEnded() {
        gesture.endCapture()
        doubleClickTask?.cancel(); doubleClickTask = nil
        notifyMode()
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            revision.advance(.monitoringInterrupted)
            refused = nil
            let owned = gesture.ownsCapture
            gesture.resumeAfterMissedEvents(controlStillDown: gesture.binding.map(Self.isDown) ?? false)
            doubleClickTask?.cancel(); doubleClickTask = nil
            notifyMode()
            if owned { loseMonitoring() }
            if isTrusted() {
                if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else {
                // The tap cannot be removed from inside its own callback.
                Task { [weak self] in
                    guard let self, !self.isTrusted() else { return }
                    self.stop()
                    self.onPermissionLost?()
                }
            }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventUserData {
            return Unmanaged.passUnretained(event)
        }
        // The revision advances before callbacks: the finishing physical event belongs
        // to the baseline captured by the controller, not an edit made after it. What
        // the gesture swallows for its own held control (a key repeat after a modifier
        // was lifted first, a drag of the held button) reaches no app and is not counted.
        if type == .otherMouseDown || type == .otherMouseUp || type == .otherMouseDragged {
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            let input = ActivationGesture.Input.mouse(button)
            if type == .otherMouseDragged {
                if gesture.owns(input) || refused == .button(button) { return nil }
                revision.advance(.drag)
                if case .awaitingMouseRelease(let owned) = recorder, button == owned { return nil }
                return Unmanaged.passUnretained(event)
            }
            if type == .otherMouseDown {
                // A release that never arrived must not swallow the release of this press.
                if refused == .button(button) { refused = nil }
                if !gesture.absorbs(input) { revision.advance(.click) }
                if press(input, event: event) { return nil }
                if case .awaitingMouseRelease(let owned) = recorder, button == owned { return nil }
                if case .recordingMouse(let completion) = recorder {
                    recorder = .awaitingMouseRelease(button)
                    completion((2...31).contains(button) ? .success(button) : .failure(.invalidMouseButton))
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }
            if refused == .button(button) { refused = nil; return nil }
            if release(input, event: event) { return nil }
            if case .awaitingMouseRelease(let owned) = recorder, button == owned { recorder = .idle; return nil }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp || type == .flagsChanged else { return Unmanaged.passUnretained(event) }
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let modifiers = Self.modifiers(event.flags)
        let input = ActivationGesture.Input.key(code, modifiers)
        if type == .keyUp {
            if refused == .key(code) { refused = nil; return nil }
            if release(input, event: event) { return nil }
            if case .awaitingRelease(let owned) = recorder, code == owned { recorder = .idle; return nil }
            return Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged {
            if gesture.modifiersChanged(modifiers) { notifyRelease(at: hostTime(of: event)); notifyMode() }
            return Unmanaged.passUnretained(event)
        }
        if refused == .key(code) {
            // Repeats of a refused key reach no app. A fresh press of it is a new question.
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
            refused = nil
        }
        if !gesture.absorbs(input) { revision.advance(.key) }
        if code == 53 {
            let cancelled = onCancel?() == true
            if cancelled { recordingEnded() }
            if case .recording(let completion) = recorder {
                recorder = .awaitingRelease(code); completion(.failure(.cancelled)); return nil
            }
            if case .recordingMouse(let completion) = recorder {
                recorder = .awaitingRelease(code); completion(.failure(.cancelled)); return nil
            }
            if cancelled { return nil }
        }
        // Owned down/repeat/up events retain priority over a shortcut recorder.
        if press(input, event: event) { return nil }
        if case .awaitingRelease(let owned) = recorder, code == owned { return nil }
        if case .recording(let completion) = recorder {
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
            recorder = .awaitingRelease(code)
            let characters = NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.uppercased()
            let printable = characters.flatMap { value -> String? in
                guard !value.isEmpty, value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return nil }
                return value
            }
            let known = KeyboardChord.defaultKeyLabel(for: code)
            do { completion(.success(try KeyboardChord(keyCode: code, modifiers: modifiers,
                keyLabel: known.hasPrefix("Key ") ? (printable ?? known) : known))) }
            catch let error as ActivationConfigurationError { completion(.failure(error)) }
            catch { completion(.failure(.invalidChord)) }
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func press(_ input: ActivationGesture.Input, event: CGEvent) -> Bool {
        let mayStart: Bool = if case .idle = recorder { true } else { false }
        let isRepeat: Bool = if case .key = input { event.getIntegerValueField(.keyboardEventAutorepeat) != 0 } else { false }
        let now = eventTime(event)
        switch gesture.press(input, at: now, configuration: configuration,
                             isRepeat: isRepeat, allowStart: mayStart) {
        case .passThrough: return false
        case .start(let binding):
            // A start leaves the gesture idle until begin(), so refusing it here passes the press on.
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            // The refused press is swallowed with its release, so it never triggers the
            // app's own action for the control (iTerm pastes on a middle click).
            if let refusal = SecureInput.current().refusal(destination: front) {
                refuse(input)
                onSecureInputRefusal?(refusal.title, refusal.detail)
                return true
            }
            switch onPress?() ?? .passed {
            case .started: break
            case .refused: refuse(input); return true
            case .passed: return false
            }
            gesture.begin(binding, at: now, doubleClickInterval: NSEvent.doubleClickInterval)
            onActivationAccepted?(binding.kind)
        case .consume: break
        case .latch:
            doubleClickTask?.cancel(); doubleClickTask = nil
            onActivationAccepted?(.handsFree)
        case .finish:
            doubleClickTask?.cancel(); doubleClickTask = nil
            notifyRelease(at: hostTime(of: event))
        }
        notifyMode()
        return true
    }

    private func refuse(_ input: ActivationGesture.Input) {
        switch input {
        case .mouse(let button): refused = .button(button)
        case .key(let code, _): refused = .key(code)
        }
    }

    private func release(_ input: ActivationGesture.Input, event: CGEvent) -> Bool {
        let physicalTime = hostTime(of: event)
        switch gesture.release(input, at: eventTime(event)) {
        case .passThrough: return false
        case .consume: break
        case .finish: notifyRelease(at: physicalTime)
        case .waitForSecondClick(let deadline, let remaining, let token):
            doubleClickTask?.cancel()
            doubleClickTask = Task { [weak self] in
                // Keep the physical first release's remaining interval even if
                // its callback was delayed and the second click is already queued.
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard !Task.isCancelled, let self, self.gesture.expire(token: token, at: deadline) else { return }
                self.doubleClickTask = nil
                self.notifyMode()
                self.notifyRelease(at: physicalTime)
            }
        }
        notifyMode()
        return true
    }

    private static func isDown(_ binding: ActivationBinding) -> Bool {
        switch binding {
        case .keyboard(let keyboard): CGEventSource.keyState(.combinedSessionState, key: keyboard.chord.keyCode)
        case .mouse(let mouse): NSEvent.pressedMouseButtons & (1 << mouse.button) != 0
        }
    }
    private static func modifiers(_ flags: CGEventFlags) -> KeyboardModifiers {
        var result = KeyboardModifiers()
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        return result
    }
    private func eventTime(_ event: CGEvent) -> TimeInterval {
        event.timestamp == 0 ? ProcessInfo.processInfo.systemUptime : Double(event.timestamp) / 1_000_000_000
    }
    private func hostTime(of event: CGEvent) -> UInt64? {
        event.timestamp == 0 ? nil : AVAudioTime.hostTime(forSeconds: Double(event.timestamp) / 1_000_000_000)
    }
    private func notifyRelease(at hostTime: UInt64?) {
        if let onReleaseAt { onReleaseAt(hostTime) } else { onRelease?() }
    }
    private func notifyMode() {
        switch gesture.kind {
        case .hold: onMouseModeChanged?(.held)
        case .handsFree: onMouseModeChanged?(.handsFree)
        case nil: onMouseModeChanged?(.inactive)
        }
    }
}
