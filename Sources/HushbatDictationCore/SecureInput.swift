import Foundation

/// macOS secure input, which an app turns on while one of its password fields has focus.
/// Some apps (Chrome is one) leave it on long after the field is gone, so it blocks only
/// dictating into the app that holds it. A holder that is not a regular app, or that macOS
/// does not name, blocks every destination. While any app holds it, macOS also hides key
/// presses from LocalFlow's event tap: only a mouse button can start a dictation then.
public enum SecureInput: Equatable, Sendable {
    case off
    case heldByApp(processID: Int32, name: String)
    case heldElsewhere(name: String?)

    public func blocks(destination processID: Int32) -> Bool {
        switch self {
        case .off: false
        case .heldByApp(let holder, _): holder == processID
        case .heldElsewhere: true
        }
    }

    /// Overlay lines for a start refused because of secure input.
    public func refusal(destination processID: Int32) -> (title: String, detail: String)? {
        guard blocks(destination: processID) else { return nil }
        switch self {
        case .off: return nil
        case .heldByApp(_, let name):
            return ("Secure input is on in \(name)", "Dictation is off while a password field has focus.")
        case .heldElsewhere(let name):
            return (name.map { "Secure input is on in \($0)" } ?? "Secure input is on",
                    "Dictation is off until the app holding it lets go.")
        }
    }
}
