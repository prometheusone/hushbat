import Foundation

/// Languages are ISO 639-1 codes ("en", "nl"), as Whisper and NaturalLanguage name them.
/// English keeps its own fast models; every other language goes to a multilingual one.
/// Speech is never translated.
public enum SpokenLanguage {
    public static let english = "en"

    /// "Dutch" for "nl"; the code itself when it has no English name.
    public static func name(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    /// Languages offered as a fixed choice, by English name. Whisper knows these and more;
    /// automatic detection finds any of them.
    public static let choices: [String] = ["ar", "cs", "da", "de", "el", "en", "es", "fi", "fr", "he", "hi", "hu",
        "it", "ja", "ko", "nl", "no", "pl", "pt", "ro", "ru", "sv", "tr", "uk", "zh"].sorted { name($0) < name($1) }

    /// A detection is trusted from this probability up.
    public static let confident = 0.5
}
