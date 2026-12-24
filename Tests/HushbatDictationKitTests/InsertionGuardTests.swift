import Carbon
import CoreGraphics
import HushbatDictationCore
import Testing
@testable import HushbatDictationKit

@MainActor private final class InteractionRevisionFixture {
    var value: UInt64 = 10
}

@Test @MainActor func destinationGuardRejectsLaterUserInputOrTapReplacement() {
    let events = InteractionRevisionFixture()
    let frozen = FocusSnapshot.InteractionGuard(revision: events.value, currentRevision: { events.value })
    #expect(frozen.isCurrent)
    events.value += 1
    #expect(!frozen.isCurrent)
    let next = FocusSnapshot.InteractionGuard(revision: events.value, currentRevision: { events.value })
    #expect(next.isCurrent)
    #expect(!frozen.isCurrent)
    events.value += 1
    #expect(!next.isCurrent)
}

@Test @MainActor func leavingTheMacStopsAPasteThatIsBeingPrepared() {
    let keys = GlobalShortcut()
    let baseline = keys.interactionRevision
    let frozen = FocusSnapshot.InteractionGuard(revision: baseline, currentRevision: { keys.interactionRevision })
    #expect(frozen.isCurrent)
    keys.personLeft()
    #expect(!frozen.isCurrent && keys.interaction(after: baseline) == .personLeft)
}

@Test func skippedPasteCanNameTheFirstInputAfterItsBaseline() {
    let revision = InteractionRevision()
    revision.advance(.click)
    let baseline = revision.current
    #expect(revision.first(after: baseline) == nil)
    revision.advance(.key)
    revision.advance(.drag)
    #expect(revision.first(after: baseline) == .key)
    for _ in 0..<14 { revision.advance(.click) }
    #expect(revision.first(after: baseline) == .key)
    // Too much has happened since to say what came first.
    revision.advance(.click)
    #expect(revision.first(after: baseline) == nil)
    #expect(revision.current == baseline + 17)
}

/// Control + Option + Space held, then Option lifted a moment before Space. Space keeps
/// repeating after the dictation has ended; LocalFlow swallows those repeats, so they
/// must not read as the user typing into the destination.
@Test(.enabled(if: !IsSecureEventInputEnabled())) @MainActor
func repeatsOfTheHeldShortcutKeyDoNotBlockThePasteButOtherTypingDoes() throws {
    let keys = GlobalShortcut()
    var baseline: UInt64?
    keys.onPress = { .started }
    keys.onReleaseAt = { _ in baseline = keys.interactionRevision; keys.recordingEnded() }
    func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, repeating: Bool = false) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
        return event
    }
    let chord: CGEventFlags = [.maskControl, .maskAlternate]
    #expect(keys.handle(.keyDown, try key(49, down: true, flags: chord)) == nil)
    #expect(keys.handle(.keyDown, try key(49, down: true, flags: chord, repeating: true)) == nil)
    _ = keys.handle(.flagsChanged, try key(58, down: false, flags: .maskControl))
    let frozen = try #require(baseline)
    #expect(keys.handle(.keyDown, try key(49, down: true, flags: .maskControl, repeating: true)) == nil)
    #expect(keys.handle(.keyDown, try key(49, down: true, flags: [], repeating: true)) == nil)
    #expect(keys.handle(.keyUp, try key(49, down: false, flags: [])) == nil)
    #expect(keys.interactionRevision == frozen)
    #expect(keys.interaction(after: frozen) == nil)

    _ = keys.handle(.keyDown, try key(0, down: true, flags: []))
    #expect(keys.interactionRevision == frozen + 1)
    #expect(keys.interaction(after: frozen) == .key)
}

/// While speech cannot start, the app refuses the press and says so itself. The app in
/// front must then see nothing of that press: iTerm pastes the clipboard on a middle click.
@Test(.enabled(if: !IsSecureEventInputEnabled())) @MainActor
func aRefusedPressOfTheControlNeverReachesTheAppInFront() throws {
    let keys = GlobalShortcut()
    var answer = GlobalShortcut.PressAnswer.refused
    var presses = 0
    keys.onPress = { presses += 1; return answer }
    func mouse(_ type: CGEventType, button: CGMouseButton = .center) throws -> CGEvent {
        try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: button))
    }
    func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, repeating: Bool = false) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down))
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
        return event
    }
    let chord: CGEventFlags = [.maskControl, .maskAlternate]

    // Refused: the click, its drag and its release are all swallowed.
    #expect(keys.handle(.otherMouseDown, try mouse(.otherMouseDown)) == nil)
    #expect(keys.handle(.otherMouseDragged, try mouse(.otherMouseDragged)) == nil)
    #expect(keys.handle(.otherMouseUp, try mouse(.otherMouseUp)) == nil)
    #expect(presses == 1)
    // The same for the keyboard shortcut, with the repeats of a key that is held.
    #expect(keys.handle(.keyDown, try key(49, down: true, flags: chord)) == nil)
    #expect(keys.handle(.keyDown, try key(49, down: true, flags: chord, repeating: true)) == nil)
    #expect(keys.handle(.keyUp, try key(49, down: false, flags: chord)) == nil)
    #expect(presses == 2)

    // Not a press for the app to answer: every event goes on, as before.
    answer = .passed
    #expect(keys.handle(.otherMouseDown, try mouse(.otherMouseDown)) != nil)
    #expect(keys.handle(.otherMouseUp, try mouse(.otherMouseUp)) != nil)
    #expect(keys.handle(.keyDown, try key(49, down: true, flags: chord)) != nil)
    #expect(keys.handle(.keyUp, try key(49, down: false, flags: chord)) != nil)

    // A release that never arrived after a refusal must not swallow the release that
    // ends the next dictation, or the microphone would stay open.
    keys.configuration = ActivationConfiguration(keyboard: nil, mouse: try MouseBinding(button: 2, behavior: .hold))
    answer = .refused
    #expect(keys.handle(.otherMouseDown, try mouse(.otherMouseDown)) == nil)
    answer = .started
    var released = 0
    keys.onReleaseAt = { _ in released += 1; keys.recordingEnded() }
    #expect(keys.handle(.otherMouseDown, try mouse(.otherMouseDown)) == nil)
    #expect(keys.handle(.otherMouseUp, try mouse(.otherMouseUp)) == nil)
    #expect(released == 1)
}

/// macOS switches a slow or unwanted event tap off. The release of the held control may be
/// lost with it, so the recording ends there. The app keeps what was said.
@Test(.enabled(if: !IsSecureEventInputEnabled())) @MainActor
func lostMonitoringEndsAnOwnedRecordingWithoutCancellingIt() async throws {
    let keys = GlobalShortcut()
    var lost = 0, cancelled = 0, withdrawn = 0
    keys.isTrusted = { true }
    keys.onPress = { .started }
    keys.onMonitoringLost = { lost += 1; keys.recordingEnded() }
    keys.onCancel = { cancelled += 1; return true }
    keys.onPermissionLost = { withdrawn += 1 }
    func press() throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true))
        event.flags = [.maskControl, .maskAlternate]
        #expect(keys.handle(.keyDown, event) == nil)
    }
    let interruption = try #require(CGEvent(source: nil))
    _ = keys.handle(.tapDisabledByTimeout, interruption)
    #expect(lost == 0)
    try press()
    _ = keys.handle(.tapDisabledByTimeout, interruption)
    #expect(lost == 1 && cancelled == 0)
    try press()
    // Permission withdrawn: monitoring is not switched on again, and the app is told.
    keys.isTrusted = { false }
    _ = keys.handle(.tapDisabledByUserInput, interruption)
    #expect(lost == 2 && cancelled == 0)
    for _ in 0..<100 where withdrawn == 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(withdrawn == 1)
}
