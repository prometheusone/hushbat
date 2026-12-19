import Foundation

public enum ActivationConfigurationError: Error, LocalizedError, Equatable, Sendable {
    case invalidChord, invalidMouseButton, invalidLabel, releasePreviousKey, cancelled
    public var errorDescription: String? {
        switch self {
        case .invalidChord: "Choose a key with Control, Option or Command, or a function key. Escape and common editing or system shortcuts are reserved."
        case .invalidMouseButton: "Choose the middle button or an auxiliary mouse button. Primary and secondary clicks stay available to your apps."
        case .invalidLabel: "The shortcut label is invalid. Record the shortcut again."
        case .releasePreviousKey: "Release the previous shortcut key or mouse button before recording another."
        case .cancelled: "Shortcut recording cancelled."
        }
    }
}

public struct KeyboardModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let control = Self(rawValue: 1)
    public static let option = Self(rawValue: 2)
    public static let shift = Self(rawValue: 4)
    public static let command = Self(rawValue: 8)
    public static let all: Self = [.control, .option, .shift, .command]
    public var glyphs: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "")
            + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

/// Physical key identity is separate from the layout-specific label captured by the UI.
public struct KeyboardChord: Codable, Equatable, Sendable {
    public let keyCode: UInt16
    public let modifiers: KeyboardModifiers
    public let keyLabel: String
    private static let functionKeys: [UInt16: String] = [122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"]
    public init(keyCode: UInt16, modifiers: KeyboardModifiers, keyLabel: String? = nil) throws {
        guard keyCode <= 127, ![53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(keyCode),
              modifiers.subtracting(.all).isEmpty,
              !modifiers.intersection([.control, .option, .command]).isEmpty || Self.functionKeys[keyCode] != nil else { throw ActivationConfigurationError.invalidChord }
        let commandOnly = modifiers == .command || modifiers == [.command, .shift]
        guard !(commandOnly && [12, 13, 4, 46, 48, 49, 8, 9, 7, 0, 6].contains(keyCode)) else {
            throw ActivationConfigurationError.invalidChord
        }
        let label = keyLabel ?? Self.defaultKeyLabel(for: keyCode)
        guard !label.isEmpty, label.count <= 40, label.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ActivationConfigurationError.invalidLabel
        }
        self.keyCode = keyCode; self.modifiers = modifiers; self.keyLabel = label
    }
    public init(legacy: HoldShortcut) {
        keyCode = 49; keyLabel = "Space"
        switch legacy {
        case .controlOptionSpace: modifiers = [.control, .option]
        case .controlShiftSpace: modifiers = [.control, .shift]
        case .optionShiftSpace: modifiers = [.option, .shift]
        }
    }
    public var displayLabel: String { modifiers.glyphs + (modifiers.isEmpty ? "" : " ") + keyLabel }
    public static func defaultKeyLabel(for code: UInt16) -> String {
        functionKeys[code] ?? [49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "Forward Delete", 123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down"][code] ?? "Key \(code)"
    }
    private enum CodingKeys: String, CodingKey { case keyCode, modifiers, keyLabel }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(keyCode: values.decode(UInt16.self, forKey: .keyCode),
                      modifiers: values.decode(KeyboardModifiers.self, forKey: .modifiers),
                      keyLabel: values.decodeIfPresent(String.self, forKey: .keyLabel))
    }
}

public enum KeyboardActivationBehavior: String, Codable, CaseIterable, Sendable { case hold, toggle }
public enum MouseActivationBehavior: String, Codable, CaseIterable, Sendable { case hold, holdAndDoubleClick, toggle }
public struct KeyboardBinding: Codable, Equatable, Sendable {
    public let chord: KeyboardChord
    public let behavior: KeyboardActivationBehavior
    public init(chord: KeyboardChord, behavior: KeyboardActivationBehavior = .hold) { self.chord = chord; self.behavior = behavior }
}
public struct MouseBinding: Codable, Equatable, Sendable {
    public let button: Int
    public let behavior: MouseActivationBehavior
    public init(button: Int = 2, behavior: MouseActivationBehavior = .holdAndDoubleClick) throws {
        guard (2...31).contains(button) else { throw ActivationConfigurationError.invalidMouseButton }
        self.button = button; self.behavior = behavior
    }
    public var displayLabel: String { button == 2 ? "Middle mouse" : "Mouse button \(button + 1)" }
    private enum CodingKeys: String, CodingKey { case button, behavior }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(button: values.decode(Int.self, forKey: .button), behavior: values.decode(MouseActivationBehavior.self, forKey: .behavior))
    }
}

public struct ActivationConfiguration: Codable, Equatable, Sendable {
    public let keyboard: KeyboardBinding?
    public let mouse: MouseBinding?
    public init(keyboard: KeyboardBinding?, mouse: MouseBinding?) { self.keyboard = keyboard; self.mouse = mouse }
    public init(legacy: HoldShortcut) {
        keyboard = KeyboardBinding(chord: KeyboardChord(legacy: legacy))
        // This fixed default is within the same validated mouse-button range.
        mouse = try! MouseBinding()
    }
    public static let `default` = ActivationConfiguration(legacy: .controlOptionSpace)
}

public enum ActivationKind: String, Codable, Equatable, Sendable { case hold, handsFree }

public enum ActivationBinding: Equatable, Sendable {
    case keyboard(KeyboardBinding), mouse(MouseBinding)
    public var kind: ActivationKind {
        switch self {
        case .keyboard(let binding): binding.behavior == .toggle ? .handsFree : .hold
        case .mouse(let binding): binding.behavior == .toggle ? .handsFree : .hold
        }
    }
}
