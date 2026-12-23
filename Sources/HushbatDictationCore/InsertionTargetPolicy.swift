import Foundation

/// These reasons are presentation-safe: they never include destination text.
public enum InsertionFallbackReason: Error, Equatable, Sendable {
    case noDestination, accessibilityUnavailable, secureInput, editorUnavailable
    case editorNotEditable, editorSecurityUnknown, invalidSelection, editorCannotBeTracked
    case applicationChanged, editorChanged, textChanged, selectionChanged, interactionChanged
    case alreadyAttempted, clipboardUnreadable, clipboardTooLarge, clipboardChanged
    case eventUnavailable, clipboardWriteFailed, clipboardRestoreFailed, clipboardRecoveryPending
    case clipboardHelperUnavailable, clipboardReadTimedOut
    case opaqueEditor(String), pasteUnconfirmed(String)

    public var code: String {
        switch self {
        case .opaqueEditor: "opaque_editor"
        case .pasteUnconfirmed: "paste_unconfirmed"
        default: String(describing: self)
        }
    }

    public var message: String {
        let recovery = " Your transcript remains available in \(LocalFlowProfile.displayName). Copy it when you are ready."
        switch self {
        case .noDestination: return "No destination app was selected when dictation finished." + recovery
        case .accessibilityUnavailable: return "Accessibility permission is unavailable." + recovery
        case .secureInput: return "Automatic paste is disabled for secure input." + recovery
        case .editorUnavailable: return "The destination does not expose a focused editor to Accessibility." + recovery
        case .editorNotEditable: return "The focused control could not be confirmed as editable." + recovery
        case .editorSecurityUnknown: return "The focused editor's security state could not be checked." + recovery
        case .invalidSelection: return "The editor reported an invalid text selection." + recovery
        case .editorCannotBeTracked: return "The editor does not expose enough information to track changes safely." + recovery
        case .applicationChanged: return "The destination app changed after dictation finished." + recovery
        case .editorChanged: return "The focused editor changed after dictation finished." + recovery
        case .textChanged: return "The destination text changed after dictation finished." + recovery
        case .selectionChanged: return "The cursor or selection changed after dictation finished." + recovery
        case .interactionChanged: return "Input changed after dictation finished, so automatic paste was skipped." + recovery
        case .alreadyAttempted: return "Delivery was already attempted. Check the destination before copying again."
        case .clipboardUnreadable: return "The existing clipboard could not be saved." + recovery
        case .clipboardTooLarge: return "The clipboard contains a large item and was preserved." + recovery
        case .clipboardChanged: return "The clipboard changed while preparing to paste." + recovery
        case .eventUnavailable: return "macOS could not create the paste shortcut." + recovery
        case .clipboardWriteFailed: return "The transcript could not be placed on the clipboard." + recovery
        case .clipboardRestoreFailed: return "The previous clipboard could not be restored. Its contents remain in memory. Use Restore clipboard in \(LocalFlowProfile.displayName). Check the destination before pasting the transcript again."
        case .clipboardRecoveryPending: return "A previous clipboard is waiting for recovery. Restore it or discard the saved clipboard in \(LocalFlowProfile.displayName) before automatic paste can continue." + recovery
        case .clipboardHelperUnavailable: return "The clipboard reader could not start. Reinstall the complete \(LocalFlowProfile.displayName) app." + recovery
        case .clipboardReadTimedOut: return "The existing clipboard took too long to read and was preserved. Copy a small item normally, then retry dictation." + recovery
        case .opaqueEditor(let app): return "Paste was sent once to \(app). This editor cannot confirm insertion; check the field before copying again."
        case .pasteUnconfirmed(let app): return "Paste was sent to \(app), but could not be verified. Check the field before copying the transcript again."
        }
    }
}

/// Terminal accessibility text describes output, not a replaceable input buffer.
/// Keep this exception confined to known terminal apps and their actual text areas.
public enum EditorTargetSemantics: Equatable, Sendable {
    case textEditor, terminal

    public static func classify(bundleIdentifier: String?, role: String?) -> Self {
        guard role == "AXTextArea",
              bundleIdentifier == "com.googlecode.iterm2" || bundleIdentifier == "com.apple.Terminal" else {
            return .textEditor
        }
        return .terminal
    }
}

/// Known text facts stay guarded even when an editor cannot supply complete readback.
public struct EditorTextSnapshot: Equatable, Sendable {
    private enum State: Sendable {
        case readable(value: String, selection: NSRange)
        case opaque(value: String?, selection: NSRange?)
        case terminal
    }
    private let state: State
    private init(_ state: State) { self.state = state }

    /// AX reports UTF-16 offsets. Converting an NSRange alone can still
    /// admit a split surrogate pair or half of a displayed character.
    private static func valid(_ selection: NSRange, in value: String?) -> Bool {
        guard selection.location >= 0, selection.length >= 0,
              selection.length < NSNotFound - selection.location else { return false }
        guard let value else { return true }
        let end = selection.location + selection.length
        guard end <= value.utf16.count else { return false }
        let start = String.Index(utf16Offset: selection.location, in: value)
        guard start.samePosition(in: value) != nil else { return false }
        return selection.length == 0 || String.Index(utf16Offset: end, in: value).samePosition(in: value) != nil
    }

    public static func capture(value: String?, selection: NSRange?, semantics: EditorTargetSemantics = .textEditor) -> Result<Self, InsertionFallbackReason> {
        // A terminal's output and selection may move without user interaction.
        // FocusSnapshot instead requires its focused element and input revision.
        if semantics == .terminal { return .success(Self(.terminal)) }
        if let selection {
            guard valid(selection, in: value) else { return .failure(.invalidSelection) }
            if let value {
                return .success(Self(.readable(value: value, selection: selection)))
            }
        }
        return .success(Self(.opaque(value: value, selection: selection)))
    }

    public var isOpaque: Bool {
        switch state { case .readable: false; case .opaque, .terminal: true }
    }

    public var isTerminal: Bool {
        if case .terminal = state { return true }
        return false
    }

    private var facts: (value: String?, selection: NSRange?) {
        switch state {
        case .readable(let original, let range): (original, range)
        case .opaque(let original, let range): (original, range)
        case .terminal: (nil, nil)
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        let a = lhs.facts, b = rhs.facts
        guard lhs.isTerminal == rhs.isTerminal, lhs.isOpaque == rhs.isOpaque,
              a.selection == b.selection else { return false }
        if let first = a.value, let second = b.value { return first.utf16.elementsEqual(second.utf16) }
        return a.value == nil && b.value == nil
    }

    public func change(value: String?, selection: NSRange?) -> InsertionFallbackReason? {
        if isTerminal { return nil }
        let (oldValue, oldSelection) = facts
        // Canonically equivalent strings can select different words at
        // identical UTF-16 offsets. Require the exact captured code units.
        if let oldValue {
            guard let value, oldValue.utf16.elementsEqual(value.utf16) else { return .textChanged }
        }
        if let oldSelection, oldSelection != selection { return .selectionChanged }
        // Previously missing facts may now expose an invalid range.
        if isOpaque, let selection, !Self.valid(selection, in: value) { return .invalidSelection }
        return nil
    }

    /// An editor can start reporting text or a selection after focus settles.
    /// Keep each newly observed fact for the remaining checks. Later evidence
    /// cannot establish the original replacement, so readback stays unverified.
    public mutating func revalidate(value: String?, selection: NSRange?) -> InsertionFallbackReason? {
        if let reason = change(value: value, selection: selection) { return reason }
        if case .opaque = state { self = Self(.opaque(value: value, selection: selection)) }
        return nil
    }

    /// Some editors report pasted line endings as CRLF.
    public static func matchesReadback(_ value: String, expected: String) -> Bool {
        let actual = value.replacingOccurrences(of: "\r\n", with: "\n")
        let wanted = expected.replacingOccurrences(of: "\r\n", with: "\n")
        return actual.utf16.elementsEqual(wanted.utf16)
    }

    public func expectedValue(replacingWith text: String) -> String? {
        guard case .readable(let value, let selection) = state else { return nil }
        let result = (value as NSString).replacingCharacters(in: selection, with: text)
        return Self.matchesReadback(value, expected: result) ? nil : result
    }
}

/// When a dictation ends with nothing to paste into, LocalFlow may bring back the
/// window it began in and paste there. An app the user chose since then is left
/// alone, even when it has no text field.
public enum FocusReturn {
    public static func isAllowed(after reason: InsertionFallbackReason, startingApplicationInFront: Bool) -> Bool {
        switch reason {
        // No app is in front, or LocalFlow itself is.
        case .noDestination: true
        // The starting app is in front, but none of its controls has focus.
        case .editorUnavailable: startingApplicationInFront
        default: false
        }
    }
}
