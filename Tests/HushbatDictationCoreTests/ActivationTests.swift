import Foundation
import Testing
import HushbatDictationCore

@Test func activationMigratesEveryLegacyShortcutAndRoundTrips() throws {
    for old in HoldShortcut.allCases {
        let configuration = ActivationConfiguration(legacy: old)
        #expect(configuration.keyboard?.chord == KeyboardChord(legacy: old))
        #expect(configuration.keyboard?.behavior == .hold)
        #expect(configuration.mouse?.button == 2)
        #expect(configuration.mouse?.behavior == .holdAndDoubleClick)
        let decoded = try JSONDecoder().decode(ActivationConfiguration.self, from: JSONEncoder().encode(configuration))
        #expect(decoded == configuration)
    }
}

@Test func activationValidatesBindingsAtConstructionAndDecode() throws {
    for code: UInt16 in [53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 128] {
        #expect(throws: ActivationConfigurationError.invalidChord) { try KeyboardChord(keyCode: code, modifiers: .control) }
    }
    #expect(throws: ActivationConfigurationError.invalidChord) { try KeyboardChord(keyCode: 0, modifiers: []) }
    #expect(throws: ActivationConfigurationError.invalidChord) { try KeyboardChord(keyCode: 0, modifiers: .shift) }
    #expect(throws: ActivationConfigurationError.invalidChord) { try KeyboardChord(keyCode: 0, modifiers: .init(rawValue: 16)) }
    #expect(try KeyboardChord(keyCode: 122, modifiers: []).displayLabel == "F1")
    #expect(try KeyboardChord(keyCode: 122, modifiers: .shift).displayLabel == "⇧ F1")
    #expect(try KeyboardChord(keyCode: 0, modifiers: [.control, .option], keyLabel: "A").displayLabel == "⌃⌥ A")
    for button in [-1, 0, 1, 32] {
        #expect(throws: ActivationConfigurationError.invalidMouseButton) { try MouseBinding(button: button) }
    }
    #expect(try MouseBinding(button: 31).button == 31)
    #expect(throws: ActivationConfigurationError.invalidLabel) { try KeyboardChord(keyCode: 0, modifiers: .control, keyLabel: "A\n") }
    let badMouse = Data(#"{"keyboard":null,"mouse":{"button":0,"behavior":"toggle"}}"#.utf8)
    #expect(throws: ActivationConfigurationError.invalidMouseButton) { try JSONDecoder().decode(ActivationConfiguration.self, from: badMouse) }
    let badKey = Data(#"{"keyboard":{"chord":{"keyCode":53,"modifiers":1,"keyLabel":"Escape"},"behavior":"hold"},"mouse":null}"#.utf8)
    #expect(throws: ActivationConfigurationError.invalidChord) { try JSONDecoder().decode(ActivationConfiguration.self, from: badKey) }
}

@Test func activationRejectsCommonEditingAndSystemCommands() throws {
    for code: UInt16 in [12, 13, 4, 46, 48, 49, 8, 9, 7, 0, 6] {
        for modifiers: KeyboardModifiers in [.command, [.command, .shift]] {
            #expect(throws: ActivationConfigurationError.invalidChord) { try KeyboardChord(keyCode: code, modifiers: modifiers) }
        }
    }
    #expect(try KeyboardChord(keyCode: 0, modifiers: [.command, .control]).modifiers == [.command, .control])
}

@Test func remappingHeldKeyRetainsOriginalReleaseAndAdoptsNextBinding() throws {
    let old = try KeyboardBinding(chord: KeyboardChord(keyCode: 0, modifiers: .control, keyLabel: "A"))
    let next = try KeyboardBinding(chord: KeyboardChord(keyCode: 1, modifiers: .option, keyLabel: "S"))
    let changed = ActivationConfiguration(keyboard: next, mouse: nil)
    var gesture = ActivationGesture()
    gesture.begin(.keyboard(old), at: 10, doubleClickInterval: 0.5)
    let action1 = gesture.press(.key(1, .option), at: 10.1, configuration: changed)
    #expect(action1 == .passThrough)
    let action2 = gesture.press(.key(0, .control), at: 10.2, configuration: changed, isRepeat: true)
    #expect(action2 == .consume)
    let action3 = gesture.modifiersChanged([.control, .shift])
    #expect(!action3)
    let action4 = gesture.modifiersChanged([])
    #expect(action4)
    let action5 = gesture.release(.key(1, []), at: 10.3)
    #expect(action5 == .passThrough)
    let action6 = gesture.release(.key(0, []), at: 10.4)
    #expect(action6 == .consume)
    let action7 = gesture.press(.key(1, .option), at: 11, configuration: changed)
    #expect(action7 == .start(.keyboard(next)))
}

@Test func cancellationKeepsOwnedKeyUpAndRecorderCannotStartAnotherCapture() throws {
    let binding = try KeyboardBinding(chord: KeyboardChord(keyCode: 0, modifiers: .control))
    let config = ActivationConfiguration(keyboard: binding, mouse: nil)
    var gesture = ActivationGesture()
    let action8 = gesture.press(.key(0, .control), at: 1, configuration: config, allowStart: false)
    #expect(action8 == .passThrough)
    gesture.begin(.keyboard(binding), at: 1, doubleClickInterval: 0.5)
    let action9 = gesture.press(.key(0, .control), at: 1.1, configuration: config, isRepeat: true, allowStart: false)
    #expect(action9 == .consume)
    gesture.endCapture()
    #expect(!gesture.ownsCapture)
    let action10 = gesture.release(.key(0, []), at: 2)
    #expect(action10 == .consume)
    let action11 = gesture.release(.key(0, []), at: 2.1)
    #expect(action11 == .passThrough)
}

@Test func keyboardToggleIgnoresRepeatsAndAllowsNormalTypingWhileLatched() throws {
    let binding = try KeyboardBinding(chord: KeyboardChord(keyCode: 0, modifiers: .control), behavior: .toggle)
    let config = ActivationConfiguration(keyboard: binding, mouse: nil)
    var gesture = ActivationGesture()
    gesture.begin(.keyboard(binding), at: 1, doubleClickInterval: 0.5)
    #expect(gesture.kind == .handsFree)
    let action12 = gesture.press(.key(0, .control), at: 1.1, configuration: config, isRepeat: true)
    #expect(action12 == .consume)
    let action13 = gesture.modifiersChanged([])
    #expect(!action13)
    let action14 = gesture.release(.key(0, []), at: 2)
    #expect(action14 == .consume)
    let action15 = gesture.press(.key(0, []), at: 3, configuration: config)
    #expect(action15 == .passThrough)
    let action16 = gesture.release(.key(0, []), at: 3.1)
    #expect(action16 == .passThrough)
    let action17 = gesture.press(.key(0, .control), at: 4, configuration: config)
    #expect(action17 == .finish)
    gesture.endCapture()
    let action18 = gesture.release(.key(0, []), at: 4.1)
    #expect(action18 == .consume)
    #expect(gesture.state == .idle)
}

@Test func mouseHoldAndToggleUseAuxiliaryButtonWithoutDelay() throws {
    for behavior: MouseActivationBehavior in [.hold, .toggle] {
        let binding = try MouseBinding(button: 4, behavior: behavior)
        let config = ActivationConfiguration(keyboard: nil, mouse: binding)
        var gesture = ActivationGesture()
        gesture.begin(.mouse(binding), at: 1, doubleClickInterval: 0.5)
        let action19 = gesture.release(.mouse(2), at: 1.1)
        #expect(action19 == .passThrough)
        let first = gesture.release(.mouse(4), at: 1.1)
        if behavior == .hold {
            #expect(first == .finish)
        } else {
            #expect(first == .consume)
            #expect(gesture.kind == .handsFree)
            let action20 = gesture.press(.mouse(4), at: 2, configuration: config)
            #expect(action20 == .finish)
            let action21 = gesture.release(.mouse(4), at: 2.1)
            #expect(action21 == .consume)
        }
        #expect(gesture.state == .idle)
    }
}

@Test func remappedDoubleClickKeepsItsOriginalButtonAndPhysicalDeadline() throws {
    let old = try MouseBinding(button: 2)
    let changed = ActivationConfiguration(keyboard: nil, mouse: try MouseBinding(button: 4, behavior: .toggle))
    var gesture = ActivationGesture()
    gesture.begin(.mouse(old), at: 10, doubleClickInterval: 0.5)
    guard case .waitForSecondClick(let deadline, let remaining, let token) = gesture.release(.mouse(2), at: 10.1) else {
        Issue.record("Expected a bounded double-click window"); return
    }
    #expect(deadline == 10.5)
    #expect(abs(remaining - 0.4) < 0.000_001)
    let action22 = gesture.press(.mouse(4), at: 10.2, configuration: changed)
    #expect(action22 == .passThrough)
    let action23 = gesture.press(.mouse(2), at: deadline, configuration: changed)
    #expect(action23 == .latch)
    let action24 = gesture.release(.mouse(2), at: 12)
    #expect(action24 == .consume)
    let action25 = gesture.expire(token: token, at: 13)
    #expect(!action25)
    let action26 = gesture.press(.mouse(2), at: 14, configuration: changed)
    #expect(action26 == .finish)
    let action27 = gesture.release(.mouse(2), at: 14.1)
    #expect(action27 == .consume)
    let action28 = gesture.press(.mouse(4), at: 15, configuration: changed)
    #expect(action28 == .start(.mouse(try #require(changed.mouse))))
}

@Test func oldDoubleClickTimerCannotFinishNewSequenceEvenWithSameDeadline() throws {
    let binding = try MouseBinding()
    var gesture = ActivationGesture()
    gesture.begin(.mouse(binding), at: 1, doubleClickInterval: 0.5)
    guard case .waitForSecondClick(_, _, let oldToken) = gesture.release(.mouse(2), at: 1.1) else { Issue.record("Missing first timer"); return }
    gesture.endCapture()
    gesture.begin(.mouse(binding), at: 1, doubleClickInterval: 0.5)
    guard case .waitForSecondClick(let deadline, _, let newToken) = gesture.release(.mouse(2), at: 1.1) else { Issue.record("Missing second timer"); return }
    let action29 = gesture.expire(token: oldToken, at: 2)
    #expect(!action29)
    let action30 = gesture.expire(token: newToken, at: deadline - 0.001)
    #expect(!action30)
    let action31 = gesture.expire(token: newToken, at: deadline)
    #expect(action31)
    let action32 = gesture.expire(token: newToken, at: deadline)
    #expect(!action32)
}

@Test func rejectedStartDoesNotOwnMouseAndLateSecondClickCannotLatch() throws {
    let config = ActivationConfiguration.default
    let binding = try #require(config.mouse)
    var gesture = ActivationGesture()
    let action33 = gesture.press(.mouse(2), at: 1, configuration: config)
    #expect(action33 == .start(.mouse(binding)))
    let action34 = gesture.release(.mouse(2), at: 1.1)
    #expect(action34 == .passThrough)
    gesture.begin(.mouse(binding), at: 2, doubleClickInterval: 0.5)
    _ = gesture.release(.mouse(2), at: 2.1)
    let action35 = gesture.press(.mouse(2), at: 2.501, configuration: config)
    #expect(action35 == .finish)
    let action36 = gesture.release(.mouse(2), at: 2.6)
    #expect(action36 == .consume)
    #expect(!gesture.ownsCapture)
}

@Test func unmodifiedFunctionKeyHoldSurvivesOtherModifierChanges() throws {
    let binding = try KeyboardBinding(chord: KeyboardChord(keyCode: 122, modifiers: []))
    var gesture = ActivationGesture()
    gesture.begin(.keyboard(binding), at: 1, doubleClickInterval: 0.5)
    let action37 = gesture.modifiersChanged(.shift)
    #expect(!action37)
    let action38 = gesture.release(.key(122, .shift), at: 2)
    #expect(action38 == .finish)
}

@Test func gestureDoesNotWaitForAReleaseThatWasDroppedWhileTheTapWasOff() throws {
    let keyboard = KeyboardBinding(chord: try KeyboardChord(keyCode: 49, modifiers: [.control, .option]))
    let mouse = try MouseBinding(button: 2, behavior: .hold)
    let configuration = ActivationConfiguration(keyboard: keyboard, mouse: mouse)
    let key = ActivationGesture.Input.key(49, [.control, .option])
    for (binding, input) in [(ActivationBinding.keyboard(keyboard), key), (.mouse(mouse), .mouse(2))] {
        // Released while events were dropped: the next press must start a new dictation.
        var missed = ActivationGesture()
        missed.begin(binding, at: 0, doubleClickInterval: 0.5)
        missed.resumeAfterMissedEvents(controlStillDown: false)
        #expect(missed.state == .idle)
        #expect(missed.press(input, at: 2, configuration: configuration) == .start(binding))

        // Still held: its repeats and eventual release stay consumed, then it is free again.
        var held = ActivationGesture()
        held.begin(binding, at: 0, doubleClickInterval: 0.5)
        held.resumeAfterMissedEvents(controlStillDown: true)
        #expect(held.state == .awaitingRelease(binding))
        #expect(held.press(input, at: 2, configuration: configuration, isRepeat: true) == .consume)
        #expect(held.release(input, at: 3) == .consume)
        #expect(held.press(input, at: 4, configuration: configuration) == .start(binding))
    }
    // A latched hands-free session holds no control down, so there is nothing to wait for.
    var latched = ActivationGesture()
    latched.begin(.keyboard(.init(chord: keyboard.chord, behavior: .toggle)), at: 0, doubleClickInterval: 0.5)
    #expect(latched.release(key, at: 0.1) == .consume)
    latched.resumeAfterMissedEvents(controlStillDown: false)
    #expect(latched.state == .idle)
}

@Test func gestureAbsorbsOnlyWhatItSwallowsForItsOwnHeldControl() throws {
    let keyboard = KeyboardBinding(chord: try KeyboardChord(keyCode: 49, modifiers: [.control, .option]))
    let configuration = ActivationConfiguration(keyboard: keyboard, mouse: nil)
    let chord = ActivationGesture.Input.key(49, [.control, .option])
    let bareSpace = ActivationGesture.Input.key(49, [])
    var held = ActivationGesture()
    // The press that starts a dictation is input like any other.
    #expect(!held.absorbs(chord))
    held.begin(.keyboard(keyboard), at: 0, doubleClickInterval: 0.5)
    #expect(held.absorbs(chord))
    // A modifier lifted before Space ends the dictation while Space still repeats.
    let ended = held.modifiersChanged([])
    #expect(ended)
    #expect(held.state == .awaitingRelease(.keyboard(keyboard)))
    #expect(held.absorbs(bareSpace))
    #expect(held.press(bareSpace, at: 1, configuration: configuration, isRepeat: true) == .consume)
    #expect(!held.absorbs(.key(0, [])))
    #expect(held.release(bareSpace, at: 2) == .consume)
    #expect(!held.absorbs(bareSpace))

    // Hands-free holds nothing down: the same key typed without its modifiers reaches the app.
    let toggle = KeyboardBinding(chord: keyboard.chord, behavior: .toggle)
    var latched = ActivationGesture()
    latched.begin(.keyboard(toggle), at: 0, doubleClickInterval: 0.5)
    #expect(latched.absorbs(chord))
    #expect(latched.release(chord, at: 0.1) == .consume)
    #expect(!latched.absorbs(bareSpace))
    #expect(latched.press(bareSpace, at: 1, configuration: ActivationConfiguration(keyboard: toggle, mouse: nil)) == .passThrough)
}
