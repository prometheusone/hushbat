import Foundation

public enum OutputMode: String, CaseIterable, Codable, Sendable {
    case cleaned = "Cleaned"
    case raw = "Raw"
}

public enum SpeechEngine: String, CaseIterable, Codable, Sendable {
    case nemotron = "Streaming"
    case whisper = "Whisper"
}

public enum FinalTextModel: String, Codable, CaseIterable, Sendable {
    case live = "Live"
    case parakeetUltra = "Parakeet Ultra"
}

public enum FinalTextPlan: Equatable, Sendable {
    case live, parakeetUltra

    /// Preparation asks which plan would run with the model ready. A session uses actual readiness.
    public static func resolve(engine: SpeechEngine, setting: FinalTextModel, finalModelReady: Bool) -> Self {
        guard finalModelReady else { return .live }
        return switch (engine, setting) {
        case (.nemotron, .parakeetUltra): .parakeetUltra
        case (.whisper, _), (.nemotron, .live): .live
        }
    }
}

/// Which text a finished dictation keeps. The live recognizer's last pass on release can
/// come back empty for one short word ("Commit") although it showed that word while
/// listening, so an empty last pass never ends a dictation by itself: the final model
/// gets the audio, and failing that the text shown while listening is kept.
public enum DictationText {
    /// What the final model (Parakeet Ultra) did; nil when it did not run.
    public enum FinalPass: Equatable, Sendable {
        case text(String)
        case failed(reason: String)
    }
    public enum Outcome: Equatable, Sendable {
        case text(String, RawTranscriptSource)
        case noSpeech
    }

    public static func choose(live: String, shown: String, final: FinalPass?, recognizer: SpeechEngine) -> Outcome {
        var reason: String?
        switch final {
        case .text(let text) where text.contains(where: { !$0.isWhitespace }): return .text(text, .parakeetUltra)
        case .text: reason = "Parakeet Ultra returned no text."
        case .failed(let failure): reason = failure
        case nil: break
        }
        if live.contains(where: { !$0.isWhitespace }) { return .text(live, reason.map { .liveFallback(recognizer, reason: $0) } ?? .live(recognizer)) }
        guard shown.contains(where: { !$0.isWhitespace }) else { return .noSpeech }
        let kept = "The live recognizer's last pass returned no text; the text shown while listening was kept."
        return .text(shown, .liveFallback(recognizer, reason: reason.map { $0 + " " + kept } ?? kept))
    }
}

/// Optional for old saved transcripts. A paste command is not proof that text appeared.
public struct DictationTiming: Codable, Equatable, Sendable {
    public var recognitionSeconds: Double
    public var cleanupSeconds: Double
    public var pasteSentSeconds: Double?
    public var visibleTextSeconds: Double?
    public var readySeconds: Double
    public var reusedCleanup: Bool

    public init(recognitionSeconds: Double, cleanupSeconds: Double, pasteSentSeconds: Double? = nil,
                visibleTextSeconds: Double? = nil, readySeconds: Double = 0, reusedCleanup: Bool = false) {
        self.recognitionSeconds = recognitionSeconds
        self.cleanupSeconds = cleanupSeconds
        self.pasteSentSeconds = pasteSentSeconds
        self.visibleTextSeconds = visibleTextSeconds
        self.readySeconds = readySeconds
        self.reusedCleanup = reusedCleanup
    }
}

public struct Transcript: Codable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let raw: String
    public let text: String
    public let mode: OutputMode
    public let processingSeconds: Double
    public let timing: DictationTiming?

    /// Kept as `date` on disk so older saved transcripts remain readable.
    public var createdAt: Date { date }

    public init(id: UUID, createdAt: Date = Date(), raw: String, text: String, mode: OutputMode, processingSeconds: Double,
                timing: DictationTiming? = nil) {
        self.id = id
        self.date = createdAt
        self.raw = raw
        self.text = text
        self.mode = mode
        self.processingSeconds = processingSeconds
        self.timing = timing
    }
}

public enum TextPolicy {
    public static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum ClipboardPolicy {
    /// Restoring a snapshot must never overwrite a newer user copy.
    public static func mayRestore(ownedChangeCount: Int, currentChangeCount: Int) -> Bool {
        ownedChangeCount == currentChangeCount
    }
}

public enum HoldShortcut: String, CaseIterable, Sendable {
    case controlOptionSpace = "Control + Option + Space"
    case controlShiftSpace = "Control + Shift + Space"
    case optionShiftSpace = "Option + Shift + Space"

    public var glyphs: String {
        switch self {
        case .controlOptionSpace: "⌃⌥ Space"
        case .controlShiftSpace: "⌃⇧ Space"
        case .optionShiftSpace: "⌥⇧ Space"
        }
    }
}
