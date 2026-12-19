/// Speech presets change only recognition.
public enum LocalModelPreset: String, CaseIterable, Sendable {
    case balanced, lightweight, expanded

    public var speech: SpeechEngine {
        switch self {
        case .balanced: .whisper
        case .lightweight, .expanded: .nemotron
        }
    }

    public var finalText: FinalTextModel {
        self == .expanded ? .parakeetUltra : .live
    }

    /// `language` is the one the person is expected to speak (ISO 639-1), nil when
    /// unknown. Never steer a multilingual user to English-only streaming.
    public static func recommended(for mac: DeviceCapability, language: String?) -> Self? {
        guard mac.appleSilicon, mac.metalAvailable, mac.memoryGiB >= 8 else { return nil }
        // Temporary load can postpone a benchmark, but should never cause the
        // saved recognizer to lose multilingual support on a larger Mac.
        return language == SpokenLanguage.english && mac.memoryGiB < 16 ? .lightweight : .balanced
    }

    /// Recognizer settings predate presets. This suggests a compatible choice
    /// without switching the installed models or overwriting preferences.
    public init(speech: SpeechEngine, finalText: FinalTextModel) {
        switch (speech, finalText) {
        case (.whisper, _): self = .balanced
        case (.nemotron, .live): self = .lightweight
        case (.nemotron, .parakeetUltra): self = .expanded
        }
    }
}
