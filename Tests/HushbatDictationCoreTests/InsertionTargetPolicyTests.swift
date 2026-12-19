import Foundation
import Testing
@testable import HushbatDictationCore

@Test func readableDestinationDetectsTextAndCaretChanges() throws {
    let snapshot = try EditorTextSnapshot.capture(value: "Hello", selection: NSRange(location: 5, length: 0)).get()
    #expect(!snapshot.isOpaque)
    #expect(snapshot.change(value: "Hello", selection: NSRange(location: 5, length: 0)) == nil)
    #expect(snapshot.change(value: "Hello!", selection: NSRange(location: 5, length: 0)) == .textChanged)
    #expect(snapshot.change(value: "Hello", selection: NSRange(location: 0, length: 0)) == .selectionChanged)
    #expect(snapshot.change(value: nil, selection: NSRange(location: 5, length: 0)) == .textChanged)
    #expect(snapshot.change(value: "Hello", selection: nil) == .selectionChanged)
}

@Test func opaqueDestinationPreservesEveryAvailableTextFact() throws {
    let valueOnly = try EditorTextSnapshot.capture(value: "Draft", selection: nil).get()
    #expect(valueOnly.isOpaque)
    #expect(valueOnly.change(value: "Draft", selection: nil) == nil)
    #expect(valueOnly.change(value: "Changed", selection: nil) == .textChanged)
    #expect(valueOnly.change(value: nil, selection: nil) == .textChanged)
    let selectionOnly = try EditorTextSnapshot.capture(value: nil, selection: NSRange(location: 7, length: 2)).get()
    #expect(selectionOnly.isOpaque)
    #expect(selectionOnly.change(value: nil, selection: NSRange(location: 7, length: 2)) == nil)
    #expect(selectionOnly.change(value: nil, selection: NSRange(location: 7, length: 0)) == .selectionChanged)
    #expect(selectionOnly.change(value: nil, selection: nil) == .selectionChanged)
}

@Test func opaqueDestinationNeverClaimsReadbackVerification() throws {
    for snapshot in [
        try EditorTextSnapshot.capture(value: nil, selection: nil).get(),
        try EditorTextSnapshot.capture(value: "Before", selection: nil).get(),
        try EditorTextSnapshot.capture(value: nil, selection: NSRange(location: 0, length: 0)).get(),
    ] {
        #expect(snapshot.isOpaque)
        #expect(snapshot.expectedValue(replacingWith: "After") == nil)
    }
}

@Test func invalidSelectionsCannotBecomeOpaqueFallbacks() {
    for range in [NSRange(location: NSNotFound, length: 0), NSRange(location: 4, length: 0),
                  NSRange(location: 2, length: 2), NSRange(location: 0, length: Int.max)] {
        #expect(EditorTextSnapshot.capture(value: "abc", selection: range) == .failure(.invalidSelection))
    }
    #expect(EditorTextSnapshot.capture(value: nil, selection: NSRange(location: NSNotFound, length: 0)) == .failure(.invalidSelection))
}

@Test func insertionUsesUTF16SelectionBoundaries() throws {
    let snapshot = try EditorTextSnapshot.capture(value: "A😀B", selection: NSRange(location: 1, length: 2)).get()
    #expect(snapshot.expectedValue(replacingWith: "word") == "AwordB")
    let end = try EditorTextSnapshot.capture(value: "A😀B", selection: NSRange(location: 4, length: 0)).get()
    #expect(end.expectedValue(replacingWith: "!") == "A😀B!")
}

@Test func identicalReplacementIsNotAnInsertionAcknowledgement() throws {
    let snapshot = try EditorTextSnapshot.capture(value: "hello", selection: NSRange(location: 0, length: 5)).get()
    #expect(snapshot.expectedValue(replacingWith: "hello") == nil)
    #expect(snapshot.expectedValue(replacingWith: "goodbye") == "goodbye")
}

@Test func terminalSemanticsRequireExactApplicationAndTextArea() {
    for bundle in ["com.googlecode.iterm2", "com.apple.Terminal"] {
        #expect(EditorTargetSemantics.classify(bundleIdentifier: bundle, role: "AXTextArea") == .terminal)
        for role in ["AXGroup", "AXTextField", "AXComboBox", "AXWindow", nil] {
            #expect(EditorTargetSemantics.classify(bundleIdentifier: bundle, role: role) == .textEditor)
        }
    }
    for bundle in ["com.googlecode.iterm2.other", "com.apple.Terminal.other", "com.example.editor", nil] {
        #expect(EditorTargetSemantics.classify(bundleIdentifier: bundle, role: "AXTextArea") == .textEditor)
    }
}

@Test func terminalOutputNeverActsAsAnEditableBufferOrAcknowledgement() throws {
    let semantics = EditorTargetSemantics.classify(bundleIdentifier: "com.googlecode.iterm2", role: "AXTextArea")
    let snapshot = try EditorTextSnapshot.capture(value: "old output", selection: NSRange(location: 10, length: 0), semantics: semantics).get()
    #expect(snapshot.isOpaque)
    #expect(snapshot.isTerminal)
    #expect(snapshot.change(value: "new background output", selection: NSRange(location: 21, length: 0)) == nil)
    #expect(snapshot.change(value: nil, selection: nil) == nil)
    #expect(snapshot.expectedValue(replacingWith: "dictation") == nil)
    // Output-buffer ranges do not describe the terminal program's input caret.
    let withoutRange = try EditorTextSnapshot.capture(value: "output", selection: NSRange(location: NSNotFound, length: 0), semantics: semantics).get()
    #expect(withoutRange.isTerminal)
}

@Test func textFieldsInsideTerminalAppsKeepNormalTextGuards() throws {
    let semantics = EditorTargetSemantics.classify(bundleIdentifier: "com.googlecode.iterm2", role: "AXTextField")
    let snapshot = try EditorTextSnapshot.capture(value: "Find", selection: NSRange(location: 4, length: 0), semantics: semantics).get()
    #expect(!snapshot.isTerminal)
    #expect(!snapshot.isOpaque)
    #expect(snapshot.change(value: "Find more", selection: NSRange(location: 9, length: 0)) == .textChanged)
    #expect(snapshot.change(value: "Find", selection: NSRange(location: 0, length: 0)) == .selectionChanged)
}

@Test func focusReturnsToTheStartingWindowOnlyWhenNothingElseWasChosen() {
    // No app in front, or LocalFlow itself.
    #expect(FocusReturn.isAllowed(after: .noDestination, startingApplicationInFront: false))
    // The starting app is in front with no focused control.
    #expect(FocusReturn.isAllowed(after: .editorUnavailable, startingApplicationInFront: true))
    // Another app was chosen, even one with nothing to type into.
    #expect(!FocusReturn.isAllowed(after: .editorUnavailable, startingApplicationInFront: false))
    // Every other refusal stands, including the ones that protect the destination.
    for reason: InsertionFallbackReason in [.interactionChanged, .applicationChanged, .editorChanged, .secureInput,
        .accessibilityUnavailable, .editorNotEditable, .editorSecurityUnknown, .textChanged, .selectionChanged] {
        #expect(!FocusReturn.isAllowed(after: reason, startingApplicationInFront: true))
    }
}
