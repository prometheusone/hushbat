/// Which recognizer wrote the raw text of a dictation.
public enum RawTranscriptSource: Codable, Equatable, Sendable {
    case live(SpeechEngine)
    case parakeetUltra
    case liveFallback(SpeechEngine, reason: String)

    public var modelName: String {
        switch self {
        case .live(let engine), .liveFallback(let engine, _): engine.rawValue
        case .parakeetUltra: FinalTextModel.parakeetUltra.rawValue
        }
    }
}
