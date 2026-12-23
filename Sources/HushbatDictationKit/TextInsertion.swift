import AppKit
import ApplicationServices
import Carbon
import HushbatDictationCore

extension SecureInput {
    /// Reads who holds secure input. macOS names the holder only in the session
    /// dictionary (`kCGSSessionSecureInputPID`, undocumented); without it every
    /// destination stays blocked.
    @MainActor public static func current() -> SecureInput {
        guard IsSecureEventInputEnabled() else { return .off }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              let holder = (session["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, holder > 0,
              let app = NSRunningApplication(processIdentifier: holder) else { return .heldElsewhere(name: nil) }
        guard app.activationPolicy == .regular else { return .heldElsewhere(name: app.localizedName) }
        return .heldByApp(processID: holder, name: app.localizedName ?? "another app")
    }
}

/// AX references never leave this actor. Remote accessibility calls cannot stall
/// the main run loop / global input tap, and each has a bounded messaging timeout.
public actor FocusSnapshot {
    public enum Capture: Sendable {
        case ready(FocusSnapshot)
        case unavailable(InsertionFallbackReason)
    }

    public struct InteractionGuard: Sendable {
        public let revision: UInt64
        private let currentRevision: @MainActor @Sendable () -> UInt64
        public init(revision: UInt64, currentRevision: @escaping @MainActor @Sendable () -> UInt64) {
            self.revision = revision
            self.currentRevision = currentRevision
        }
        @MainActor public var isCurrent: Bool { currentRevision() == revision }
    }

    public struct Application: Sendable {
        let processID: pid_t
        let name: String
        let bundleIdentifier: String?

        @MainActor public static func current() -> Application? {
            guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  !SecureInput.current().blocks(destination: app.processIdentifier) else { return nil }
            return Application(processID: app.processIdentifier, name: app.localizedName ?? "your app",
                               bundleIdentifier: app.bundleIdentifier)
        }
    }
    // The same actor-confined editor retains observations across ready and claimed.
    private final class Editor {
        enum Delivery {
            case paste
            case tabTitle(ITermTabTitle)
        }
        let element: AXUIElement
        var text: EditorTextSnapshot
        let delivery: Delivery

        init(element: AXUIElement, text: EditorTextSnapshot, delivery: Delivery) {
            self.element = element
            self.text = text
            self.delivery = delivery
        }
    }
    private enum State {
        case unavailable, ready(Editor), claimed(Editor)
        var editor: Editor? {
            switch self { case .unavailable: nil; case .ready(let editor), .claimed(let editor): editor }
        }
    }
    let processID: pid_t
    public nonisolated let appName: String
    public nonisolated let bundleIdentifier: String?
    let interaction: InteractionGuard?
    private var state: State = .unavailable

    private init(application: Application, interaction: InteractionGuard?) {
        processID = application.processID
        appName = application.name
        bundleIdentifier = application.bundleIdentifier
        self.interaction = interaction
    }

    @MainActor public static func capture(application: Application?, interaction: InteractionGuard? = nil) async -> Capture {
        guard AXIsProcessTrusted() else { return .unavailable(.accessibilityUnavailable) }
        guard !SecureInput.current().blocks(destination: application?.processID ?? 0) else { return .unavailable(.secureInput) }
        guard !Task.isCancelled, let application else { return .unavailable(.noDestination) }
        guard interaction != nil else { return .unavailable(.editorCannotBeTracked) }
        if interaction?.isCurrent == false { return .unavailable(.interactionChanged) }
        let snapshot = FocusSnapshot(application: application, interaction: interaction)
        if let reason = await snapshot.readFocus() { return .unavailable(reason) }
        if let reason = await snapshot.validationFailure() { return .unavailable(reason) }
        if interaction?.isCurrent == false { return .unavailable(.interactionChanged) }
        return .ready(snapshot)
    }

    /// The finish destination: whatever has focus at release or, when nothing has,
    /// the window the dictation began in. This is the one place LocalFlow moves focus
    /// itself; every later check still applies to the destination it lands on.
    @MainActor public static func capture(application: Application?, returningTo origin: FocusOrigin?,
                                          interaction: InteractionGuard) async -> Capture {
        let first = await capture(application: application, interaction: interaction)
        // Closing a modal editor must never redirect its dictation to the
        // underlying terminal, including through the window-return path.
        if let origin, origin.application.bundleIdentifier == ITermTabTitle.bundleID {
            switch await origin.releaseTarget() {
            case .changed: return .unavailable(.editorChanged)
            case .tabTitle:
                guard application?.processID == origin.application.processID else { return .unavailable(.applicationChanged) }
                if case .ready(let snapshot) = first, await !snapshot.isTabTitle { return .unavailable(.editorChanged) }
                return first
            case .ordinary: break
            }
        }
        guard case .unavailable(let reason) = first, let origin, !Task.isCancelled, interaction.isCurrent,
              FocusReturn.isAllowed(after: reason, startingApplicationInFront: application?.processID == origin.application.processID),
              await origin.bringBack() else { return first }
        // The app needs a moment to hand focus back to a control in the raised window.
        var returned = first
        for _ in 0..<4 {
            returned = await capture(application: origin.application, interaction: interaction)
            guard case .unavailable(.editorUnavailable) = returned, !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(120))
        }
        return returned
    }

    private func readFocus() -> InsertionFallbackReason? {
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, 0.15)
        let delivery: Editor.Delivery
        if bundleIdentifier == ITermTabTitle.bundleID {
            switch ITermTabTitle.focusedWindow(in: application, bundleID: bundleIdentifier) {
            case .unavailable: return .editorChanged
            case .ordinary: delivery = .paste
            case .tabTitle(let title): delivery = .tabTitle(title)
            }
        } else {
            delivery = .paste
        }
        guard let rawElement = Self.attribute(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(rawElement) == AXUIElementGetTypeID() else {
            if case .tabTitle = delivery { return .editorChanged }
            return .editorUnavailable
        }
        let element = rawElement as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)
        if case .tabTitle(let title) = delivery {
            guard CFEqual(title.field, element), title.isWritable(processID: processID) else { return .editorChanged }
        }
        if let reason = Self.editorFailure(element, delivery: delivery) { return reason }
        let semantics = EditorTargetSemantics.classify(bundleIdentifier: bundleIdentifier,
            role: Self.attribute(element, kAXRoleAttribute) as? String)
        let text: EditorTextSnapshot
        // iTerm's AXValue is screen + scrollback; its setter is a no-op. Do not
        // fetch or compare terminal output as if it were an editable text field.
        // https://github.com/gnachman/iTerm2/blob/master/sources/TerminalView/PTYTextView.m
        let value = semantics == .terminal ? nil : Self.attribute(element, kAXValueAttribute) as? String
        let selection = semantics == .terminal ? nil : Self.selectedRange(element)
        switch EditorTextSnapshot.capture(value: value, selection: selection, semantics: semantics) {
        case .success(let snapshot): text = snapshot
        case .failure(let reason): return reason
        }
        if case .tabTitle = delivery {
            guard !text.isOpaque else { return .invalidSelection }
        } else if text.isOpaque {
            guard interaction != nil else { return .editorCannotBeTracked }
            guard text.isTerminal || Self.canEdit(element) else { return .editorNotEditable }
        }
        state = .ready(Editor(element: element, text: text, delivery: delivery))
        return nil
    }

    private var isTabTitle: Bool {
        if case .tabTitle = state.editor?.delivery { return true }
        return false
    }

    var isOpaque: Bool { state.editor?.text.isOpaque ?? false }

    /// One captured destination can be claimed only once, even if callers race or retry.
    func claim() -> InsertionFallbackReason? {
        guard case .ready(let editor) = state else { return .alreadyAttempted }
        state = .claimed(editor)
        return nil
    }

    @MainActor func immediateFailure() -> InsertionFallbackReason? {
        if !AXIsProcessTrusted() { return .accessibilityUnavailable }
        if SecureInput.current().blocks(destination: processID) { return .secureInput }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != processID { return .applicationChanged }
        if interaction?.isCurrent != true || Task.isCancelled { return .interactionChanged }
        return nil
    }

    func validationFailure() async -> InsertionFallbackReason? {
        guard let editor = state.editor else { return .editorUnavailable }
        if let reason = await immediateFailure() { return reason }
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, 0.15)
        switch editor.delivery {
        case .tabTitle(let title):
            guard title.isFocused(in: application), title.isWritable(processID: processID) else { return .editorChanged }
        case .paste:
            guard let focused = Self.attribute(application, kAXFocusedUIElementAttribute),
                  CFEqual(focused, editor.element) else { return .editorChanged }
        }
        if let reason = Self.editorFailure(editor.element, delivery: editor.delivery) { return reason }
        if editor.text.isTerminal {
            guard EditorTargetSemantics.classify(bundleIdentifier: bundleIdentifier,
                role: Self.attribute(editor.element, kAXRoleAttribute) as? String) == .terminal else { return .editorChanged }
            return nil
        }
        if editor.text.isOpaque && !Self.canEdit(editor.element) { return .editorNotEditable }
        return editor.text.revalidate(value: Self.attribute(editor.element, kAXValueAttribute) as? String,
                                      selection: Self.selectedRange(editor.element))
    }

    func expectedValue(replacingWith text: String) -> String? {
        state.editor?.text.expectedValue(replacingWith: text)
    }

    func containsExpectedValue(_ expected: String?) -> Bool {
        guard let expected, let editor = state.editor,
              let value = Self.attribute(editor.element, kAXValueAttribute) as? String else { return false }
        return EditorTextSnapshot.matchesReadback(value, expected: expected)
    }

    /// nil means this is an ordinary paste destination. Once a sheet was
    /// captured, even a failed write is a final outcome for this destination.
    func insertTabTitleIfNeeded(_ text: String) async -> InsertionOutcome? {
        guard let editor = state.editor, case .tabTitle(let title) = editor.delivery else { return nil }
        if let reason = claim() { return .manual(reason) }
        guard !text.isEmpty, !text.contains(where: \.isNewline) else { return .manual(.invalidSelection) }
        let expected = editor.text.expectedValue(replacingWith: text)
        if let reason = await validationFailure() { return .manual(reason) }
        if let reason = await immediateFailure() { return .manual(reason) }
        guard !Task.isCancelled else { return .manual(.interactionChanged) }
        // An identical replacement already has the requested value.
        guard let expected else { return .inserted(appName) }
        return title.replaceSelection(with: text, expected: expected, appName: appName)
    }

    private static func editorFailure(_ element: AXUIElement, delivery: Editor.Delivery) -> InsertionFallbackReason? {
        guard let role = attribute(element, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { return .editorNotEditable }
        if let enabled = attribute(element, kAXEnabledAttribute) as? Bool, !enabled { return .editorNotEditable }
        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        let context: SubroleContext
        switch delivery {
        case .paste: context = .standard
        case .tabTitle: context = .verifiedTabTitle
        }
        return subroleFailure(role: role, status: status, subrole: subrole, context: context)
    }

    enum SubroleContext { case standard, verifiedTabTitle }

    static func subroleFailure(role: String, status: AXError, subrole: CFTypeRef?,
                               context: SubroleContext) -> InsertionFallbackReason? {
        if status == .success {
            if let subrole {
                guard let name = subrole as? String else { return .editorSecurityUnknown }
                if name == kAXSecureTextFieldSubrole { return .secureInput }
            }
        } else if status != .noValue && status != .attributeUnsupported {
            return .editorSecurityUnknown
        }
        // Standard text areas/comboboxes need not expose a subrole. An opaque
        // text field with an unsupported subrole cannot exclude password input.
        if status == .attributeUnsupported && role == kAXTextFieldRole {
            guard context == .verifiedTabTitle else { return .editorSecurityUnknown }
        }
        return nil
    }

    private static func canEdit(_ element: AXUIElement) -> Bool {
        for name in [kAXValueAttribute, kAXSelectedTextAttribute] {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue {
                return true
            }
        }
        return false
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func selectedRange(_ element: AXUIElement) -> NSRange? {
        guard let raw = attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
}

/// The app and window in front when a dictation began. Its accessibility reference
/// stays on this actor, like every other remote accessibility call.
public actor FocusOrigin {
    public nonisolated let application: FocusSnapshot.Application
    private var window = ITermTabTitle.Window.unavailable

    public init(_ application: FocusSnapshot.Application) { self.application = application }

    /// Called straight after the press, off the main thread.
    public func rememberWindow() {
        let element = AXUIElementCreateApplication(application.processID)
        AXUIElementSetMessagingTimeout(element, 0.15)
        window = ITermTabTitle.focusedWindow(in: element, bundleID: application.bundleIdentifier)
    }

    enum ReleaseTarget { case ordinary, tabTitle, changed }

    func releaseTarget() -> ReleaseTarget {
        switch window {
        case .ordinary: return .ordinary
        case .unavailable: return .changed
        case .tabTitle(let title):
            let app = AXUIElementCreateApplication(application.processID)
            AXUIElementSetMessagingTimeout(app, 0.15)
            return title.isFocused(in: app) ? .tabTitle : .changed
        }
    }

    /// Raises the remembered window and makes its app frontmost. True once macOS
    /// reports that app in front; a window that has since closed is simply skipped.
    func bringBack() async -> Bool {
        let processID = application.processID
        guard let running = NSRunningApplication(processIdentifier: processID), !running.isTerminated else { return false }
        let element = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(element, 0.15)
        if case .ordinary(let window) = window {
            AXUIElementSetMessagingTimeout(window, 0.15)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        running.activate(options: [])
        for _ in 0..<20 {
            if await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier == processID }) { return true }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
        }
        return false
    }
}

public enum InsertionOutcome: Equatable, Sendable {
    case inserted(String)
    case manual(InsertionFallbackReason)
    case unverified(InsertionFallbackReason)

    public var message: String {
        switch self {
        case .inserted(let app): "Inserted into \(app)."
        case .manual(let reason), .unverified(let reason): reason.message
        }
    }
}

/// The key that types "v" with Command held in the active keyboard layout.
/// Key code 9 is V only where V keeps its QWERTY position. On Dvorak, bépo or
/// Colemak-DH that key is another letter, so Command with it is another command.
public enum PasteKey {
    static let qwerty: CGKeyCode = 9

    /// `letter` gives what a key types with Command held, or nil when unknown.
    /// An unreadable layout, or one without a "v", keeps the QWERTY position.
    static func code(letter: (CGKeyCode) -> String?) -> CGKeyCode {
        if letter(qwerty) == "v" { return qwerty }
        return (0...50).lazy.map { CGKeyCode($0) }.first { letter($0) == "v" } ?? qwerty
    }

    /// Reads the keyboard layout, not the input method in front of it, so a
    /// Japanese or Chinese input method still resolves through its Latin layout.
    @MainActor public static func current() -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return qwerty }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        let command = UInt32(cmdKey >> 8) & 0xFF
        let keyboard = UInt32(LMGetKbdType())
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return qwerty }
            return code { key in
                var deadKeys: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, key, UInt16(kUCKeyActionDown), command, keyboard,
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys,
                                            characters.count, &length, &characters)
                guard status == noErr, length > 0 else { return nil }
                return String(utf16CodeUnits: characters, count: length).lowercased()
            }
        }
    }
}

/// A narrow seam for exercising the real insertion transaction with a fake
/// destination. Production closures retain only the captured editor, never retarget.
struct InsertionDestination: Sendable {
    let appName: String
    let opaque: Bool
    let claim: @Sendable () async -> InsertionFallbackReason?
    let validate: @Sendable () async -> InsertionFallbackReason?
    let immediateFailure: @MainActor @Sendable () -> InsertionFallbackReason?
    let preparePaste: @MainActor @Sendable () -> (@MainActor @Sendable () -> Void)?
    let acknowledged: @Sendable (String) async -> Bool
}

@MainActor
public enum TextInsertion {
    public enum Progress { case sent, visible }
    private static let clipboard = InsertionClipboard()

    public static var hasPendingClipboardRecovery: Bool {
        get async { await clipboard.hasPendingRecovery }
    }
    public static func retryClipboardRestoration() async -> ClipboardRecoveryOutcome {
        await clipboard.retryRestoration()
    }
    public static func dismissClipboardRecovery() async { await clipboard.dismissRecovery() }

    public static func insert(_ text: String, into capture: FocusSnapshot.Capture,
                              onProgress: @MainActor (Progress) -> Void = { _ in }) async -> InsertionOutcome {
        let target: FocusSnapshot
        switch capture {
        case .ready(let snapshot): target = snapshot
        case .unavailable(let reason): return .manual(reason)
        }
        if let result = await target.insertTabTitleIfNeeded(text) {
            switch result {
            case .inserted: onProgress(.sent); onProgress(.visible)
            case .unverified: onProgress(.sent)
            case .manual: break
            }
            return result
        }
        let destination = InsertionDestination(appName: target.appName, opaque: await target.isOpaque,
            claim: { await target.claim() }, validate: { await target.validationFailure() },
            immediateFailure: { target.immediateFailure() }, preparePaste: {
                let key = PasteKey.current()
                guard let source = CGEventSource(stateID: .combinedSessionState),
                      let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return nil }
                down.flags = .maskCommand; up.flags = .maskCommand
                down.setIntegerValueField(.eventSourceUserData, value: GlobalShortcut.syntheticEventUserData)
                up.setIntegerValueField(.eventSourceUserData, value: GlobalShortcut.syntheticEventUserData)
                return { down.postToPid(target.processID); up.postToPid(target.processID) }
            }, acknowledged: { text in
                let expected = await target.expectedValue(replacingWith: text)
                return await target.containsExpectedValue(expected)
            })
        return await insert(text, destination: destination, clipboard: clipboard, onProgress: onProgress)
    }

    static func insert(_ text: String, destination: InsertionDestination, clipboard: InsertionClipboard,
                       onProgress: @MainActor (Progress) -> Void = { _ in }) async -> InsertionOutcome {
        if let reason = await destination.claim() { return .manual(reason) }
        if let reason = await destination.validate() { return .manual(reason) }
        let ticket: InsertionClipboard.Ticket
        switch await clipboard.prepare() {
        case .success(let value): ticket = value
        case .failure(let reason): return .manual(reason)
        }
        if let reason = await destination.validate() {
            await clipboard.abandon(ticket)
            return .manual(reason)
        }
        guard !Task.isCancelled, let sendPaste = destination.preparePaste() else {
            await clipboard.abandon(ticket)
            return .manual(.eventUnavailable)
        }
        let ownedCount: Int
        switch await clipboard.stage(text, ticket: ticket) {
        case .success(let count): ownedCount = count
        case .failure(let reason): return .manual(reason)
        }
        var finalFailure = await destination.validate()
        if finalFailure == nil { finalFailure = destination.immediateFailure() }
        // Another process may copy while the final security and focus checks run.
        // Check the staged generation after those calls, immediately before dispatch.
        if finalFailure == nil && !clipboard.matches(ownedCount) { finalFailure = .clipboardChanged }
        if finalFailure == nil && Task.isCancelled { finalFailure = .interactionChanged }
        if let finalFailure {
            let restoration = await clipboard.restore(ticket)
            return .manual(restoration == .failed ? .clipboardRestoreFailed : finalFailure)
        }
        // No suspension between the final revision/security check and event posting.
        sendPaste()
        onProgress(.sent)
        var verified = false
        // A posted paste owns restoration even if its caller is cancelled.
        for _ in 0..<30 {
            // This tiny unstructured wait cannot inherit caller cancellation:
            // otherwise all sleeps throw immediately and restoration can race
            // the destination's first opportunity to consume the paste event.
            await Task.detached { try? await Task.sleep(for: .milliseconds(40)) }.value
            if await destination.acknowledged(text) {
                verified = true
                onProgress(.visible)
                break
            }
        }
        let restoration = await clipboard.restore(ticket)
        if restoration == .failed { return .unverified(.clipboardRestoreFailed) }
        return verified ? .inserted(destination.appName)
            : .unverified(destination.opaque ? .opaqueEditor(destination.appName) : .pasteUnconfirmed(destination.appName))
    }
}
