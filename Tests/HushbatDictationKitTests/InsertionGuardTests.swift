import Carbon
import CoreGraphics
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
    keys.onPress = { true }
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
