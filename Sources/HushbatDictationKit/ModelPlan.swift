import Foundation
import HushbatDictationCore

/// A preset is a deliberate action. Never infer permission to add another
/// speech component from a legacy combination of recognizer and final text.
public enum SpeechModelSelection: Equatable, Sendable {
    case manual(SpeechEngine, FinalTextModel)
    case preset(LocalModelPreset)

    public init(defaults: UserDefaults) {
        let speech = SpeechEngine(rawValue: defaults.string(forKey: "speechEngine") ?? "") ?? .nemotron
        let final = FinalTextModel(rawValue: defaults.string(forKey: "finalTextModel") ?? "") ?? .live
        if let preset = LocalModelPreset(rawValue: defaults.string(forKey: "speechPreset") ?? ""),
           preset.speech == speech, preset.finalText == final {
            self = .preset(preset)
        } else {
            self = .manual(speech, final)
        }
    }

    public func save(in defaults: UserDefaults) {
        defaults.set(speech.rawValue, forKey: "speechEngine")
        defaults.set(finalText.rawValue, forKey: "finalTextModel")
        defaults.set(preset?.rawValue, forKey: "speechPreset")
    }

    public var preset: LocalModelPreset? {
        if case .preset(let value) = self { return value }
        return nil
    }

    public var speech: SpeechEngine {
        switch self {
        case .manual(let engine, _): engine
        case .preset(let preset): preset.speech
        }
    }

    public var finalText: FinalTextModel {
        switch self {
        case .manual(_, let model): model
        case .preset(let preset): preset.finalText
        }
    }

    public var components: [ModelStore.Component] {
        if preset == .expanded { return [.streaming, .whisper, .finalSpeech] }
        let live: ModelStore.Component = speech == .nemotron ? .streaming : .whisper
        let plan = FinalTextPlan.resolve(engine: speech, setting: finalText, finalModelReady: true)
        return plan == .parakeetUltra ? [live, .finalSpeech] : [live]
    }
}

public struct ModelPlanRow: Identifiable, Equatable, Sendable {
    public let component: ModelStore.Component
    public var id: String { component.rawValue }
    public var title: String { component.title }
    public let totalBytes: Int64
    /// Presence is a disk-space estimate only. Verification still reads SHA-256.
    public let missingBytes: Int64
}
