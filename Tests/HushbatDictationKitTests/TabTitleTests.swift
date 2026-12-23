import ApplicationServices
import Foundation
import HushbatDictationCore
import Testing
@testable import HushbatDictationKit

@Test func tabTitleOnlyInspectsKnownITermDialogs() {
    let terminal = "com.googlecode.iterm2"
    #expect(ITermTabTitle.classify(bundleID: terminal, role: kAXSheetRole, subrole: nil) == .dialog)
    for subrole in [kAXDialogSubrole, kAXSystemDialogSubrole] {
        #expect(ITermTabTitle.classify(bundleID: terminal, role: kAXWindowRole, subrole: subrole) == .dialog)
    }
    #expect(ITermTabTitle.classify(bundleID: terminal, role: kAXWindowRole,
                                  subrole: kAXStandardWindowSubrole) == .ordinary)
    #expect(ITermTabTitle.classify(bundleID: terminal, role: nil, subrole: nil) == .unavailable)
    #expect(ITermTabTitle.classify(bundleID: terminal, role: kAXWindowRole, subrole: nil) == .unavailable)
    for other in ["com.apple.Terminal", "com.googlecode.iterm2.other", nil] {
        #expect(ITermTabTitle.classify(bundleID: other, role: kAXSheetRole, subrole: nil) == .ordinary)
    }
}

@Test func unsupportedSubroleExceptionRequiresVerifiedTitle() {
    #expect(FocusSnapshot.subroleFailure(role: kAXTextFieldRole, status: .attributeUnsupported,
        subrole: nil, context: .standard) == .editorSecurityUnknown)
    #expect(FocusSnapshot.subroleFailure(role: kAXTextFieldRole, status: .attributeUnsupported,
        subrole: nil, context: .verifiedTabTitle) == nil)
    #expect(FocusSnapshot.subroleFailure(role: kAXTextAreaRole, status: .attributeUnsupported,
        subrole: nil, context: .standard) == nil)
    for context in [FocusSnapshot.SubroleContext.standard, .verifiedTabTitle] {
        #expect(FocusSnapshot.subroleFailure(role: kAXTextFieldRole, status: .success,
            subrole: kAXSecureTextFieldSubrole as CFString, context: context) == .secureInput)
        #expect(FocusSnapshot.subroleFailure(role: kAXTextFieldRole, status: .cannotComplete,
            subrole: nil, context: context) == .editorSecurityUnknown)
        #expect(FocusSnapshot.subroleFailure(role: kAXTextFieldRole, status: .success,
            subrole: kCFBooleanFalse, context: context) == .editorSecurityUnknown)
    }
}

@Test func tabTitleSelectionIsReadableAndNeverClassifiedAsShellOutput() throws {
    let semantics = EditorTargetSemantics.classify(bundleIdentifier: "com.googlecode.iterm2", role: kAXTextFieldRole)
    let original = "A 🧑🏽‍💻 test Z"
    let selection = (original as NSString).range(of: "🧑🏽‍💻 test")
    let title = try EditorTextSnapshot.capture(value: original, selection: selection, semantics: semantics).get()
    #expect(!title.isOpaque)
    #expect(title.expectedValue(replacingWith: "project") == "A project Z")
    #expect(title.change(value: original, selection: NSRange(location: 2, length: 0)) == .selectionChanged)
    #expect(title.change(value: original + "x", selection: selection) == .textChanged)
    #expect(title.change(value: original, selection: nil) == .selectionChanged)
    #expect(EditorTargetSemantics.classify(bundleIdentifier: "com.googlecode.iterm2",
                                           role: kAXTextAreaRole) == .terminal)
}
