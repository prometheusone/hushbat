import ApplicationServices
import Foundation

/// iTerm's title editor is an AppKit text field with no AXSubrole. Only the
/// focused, writable field of this specific sheet may use selected-text writes.
/// Keep these references on the focus actor. Never type into the process.
struct ITermTabTitle {
    static let bundleID = "com.googlecode.iterm2"
    private static let name = "Set Tab Title"
    let window: AXUIElement
    let field: AXUIElement
    private let heading: (element: AXUIElement, attribute: String)

    enum Window {
        case unavailable
        case ordinary(AXUIElement)
        case tabTitle(ITermTabTitle)
    }

    enum Kind { case unavailable, ordinary, dialog }

    static func classify(bundleID: String?, role: String?, subrole: String?) -> Kind {
        guard bundleID == Self.bundleID else { return .ordinary }
        switch role {
        case kAXSheetRole: return .dialog
        case kAXWindowRole:
            guard let subrole else { return .unavailable }
            return subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole ? .dialog : .ordinary
        default: return .unavailable
        }
    }

    /// Use one focused-window read. Never treat a failed lookup as confirmation
    /// that the window behind a sheet is safe to receive a paste.
    static func focusedWindow(in app: AXUIElement, bundleID: String?) -> Window {
        let read = FocusSnapshot.attribute
        guard let raw = read(app, kAXFocusedWindowAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .unavailable }
        let window = raw as! AXUIElement
        guard bundleID == Self.bundleID else { return .ordinary(window) }
        AXUIElementSetMessagingTimeout(window, 0.15)
        let role = read(window, kAXRoleAttribute) as? String
        let subrole = role == kAXWindowRole ? read(window, kAXSubroleAttribute) as? String : nil
        switch classify(bundleID: bundleID, role: role, subrole: subrole) {
        case .unavailable: return .unavailable
        case .ordinary: return .ordinary(window)
        case .dialog: return inspect(window)
        }
    }

    /// Examine only labels and control roles in a small dialog. In particular
    /// never read the terminal view, another editor's value or a window list.
    private static func inspect(_ window: AXUIElement) -> Window {
        let read = FocusSnapshot.attribute
        let deadline = ContinuousClock.now + .milliseconds(150)
        var heading: (AXUIElement, String)?
        if read(window, kAXTitleAttribute) as? String == name { heading = (window, kAXTitleAttribute) }
        else if read(window, kAXDescriptionAttribute) as? String == name { heading = (window, kAXDescriptionAttribute) }
        var fields: [AXUIElement] = []
        var remaining = 32
        var containers = [window]
        for _ in 0...3 {
            var next: [AXUIElement] = []
            for container in containers {
                guard ContinuousClock.now < deadline,
                      let children = read(container, kAXChildrenAttribute) as? [AXUIElement],
                      children.count <= remaining else { return .unavailable }
                remaining -= children.count
                for child in children {
                    guard ContinuousClock.now < deadline else { return .unavailable }
                    AXUIElementSetMessagingTimeout(child, 0.15)
                    guard let role = read(child, kAXRoleAttribute) as? String else { return .unavailable }
                    switch role {
                    case kAXGroupRole, kAXScrollAreaRole:
                        next.append(child)
                    case kAXStaticTextRole where heading == nil:
                        if read(child, kAXValueAttribute) as? String == name { heading = (child, kAXValueAttribute) }
                    case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
                        fields.append(child)
                    default: break
                    }
                }
            }
            if next.isEmpty {
                guard let heading else { return .ordinary(window) }
                guard fields.count == 1, let field = fields.first else { return .unavailable }
                return .tabTitle(Self(window: window, field: field, heading: heading))
            }
            containers = next
        }
        return .unavailable
    }

    func isFocused(in app: AXUIElement) -> Bool {
        guard let front = FocusSnapshot.attribute(app, kAXFocusedWindowAttribute), CFEqual(front, window),
              FocusSnapshot.attribute(heading.element, heading.attribute) as? String == Self.name,
              let focused = FocusSnapshot.attribute(app, kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(focused, field)
    }

    func isWritable(processID: pid_t) -> Bool {
        let read = FocusSnapshot.attribute
        var owner: pid_t = 0
        guard AXUIElementGetPid(window, &owner) == .success, owner == processID,
              AXUIElementGetPid(field, &owner) == .success, owner == processID,
              read(field, kAXRoleAttribute) as? String == kAXTextFieldRole,
              read(field, kAXFocusedAttribute) as? Bool == true,
              read(field, kAXEnabledAttribute) as? Bool == true else { return false }
        var writable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success &&
            writable.boolValue
    }

    func replaceSelection(with text: String, expected: String, appName: String) -> InsertionOutcome {
        // A timeout may mean the write succeeded. Never retry or fall back to
        // Command-V, which could reach the shell after the sheet disappears.
        let status = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        guard status == .success || status == .cannotComplete else { return .manual(.editorNotEditable) }
        guard let value = FocusSnapshot.attribute(field, kAXValueAttribute) as? String,
              value.utf16.elementsEqual(expected.utf16) else {
            return .unverified(.pasteUnconfirmed(appName))
        }
        return .inserted(appName)
    }
}
