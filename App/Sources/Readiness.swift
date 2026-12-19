// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import HushbatDictationCore
import HushbatDictationKit

/// Whether the selected recognizer can be used, and why not.
enum EngineState: Equatable {
    case missing(ModelStore.Component)
    case loading
    case failed(String)
    case loaded
}

/// The one thing between the person and a dictation, in the order they have to deal with it.
enum Readiness: Equatable {
    case microphoneNeeded
    case accessibilityNeeded
    case modelMissing(String)
    case modelLoading
    case modelFailed(String)
    case shortcutUnavailable
    case ready

    static func resolve(microphone: Bool, accessibility: Bool, shortcut: Bool, engine: EngineState) -> Readiness {
        if !microphone { return .microphoneNeeded }
        if !accessibility { return .accessibilityNeeded }
        switch engine {
        case .missing(let component): return .modelMissing(component.title)
        case .loading: return .modelLoading
        case .failed(let reason): return .modelFailed(reason)
        case .loaded: break
        }
        return shortcut ? .ready : .shortcutUnavailable
    }

    var isReady: Bool { self == .ready }

    var title: String {
        switch self {
        case .microphoneNeeded: "Allow the microphone"
        case .accessibilityNeeded: "Allow Accessibility"
        case .modelMissing: "Download a speech model"
        case .modelLoading: "Loading the speech model"
        case .modelFailed: "The speech model did not load"
        case .shortcutUnavailable: "The shortcut could not start"
        case .ready: "Ready"
        }
    }

    func detail(instruction: String) -> String {
        switch self {
        case .microphoneNeeded: "Hushbat Open listens only while you dictate."
        case .accessibilityNeeded: "It is how the shortcut is seen and how the text is put where your cursor is."
        case .modelMissing(let name): "\(name) is selected and is not on this Mac yet."
        case .modelLoading: "This takes a few seconds, longer the first time."
        case .modelFailed(let reason): reason
        case .shortcutUnavailable: "macOS refused the keyboard listener. Quit and open Hushbat Open again."
        case .ready: instruction
        }
    }
}

/// What the floating panel shows.
enum Overlay: Equatable {
    case listening(text: String, handsFree: Bool)
    case writing
    case notice(title: String, detail: String)

    /// The packages word their messages for the Hushbat app. Here the text waits in the menu bar,
    /// and the app has another name.
    static func own(_ message: String) -> String {
        let theirs = " Your transcript remains available in \(LocalFlowProfile.displayName). Copy it when you are ready."
        return message
            .replacingOccurrences(of: theirs, with: " The text waits under Copy Last Dictation in the menu bar.")
            .replacingOccurrences(of: LocalFlowProfile.displayName, with: "Hushbat Open")
    }

    /// The end of a long text, cut at a word, so the newest words stay in view.
    static func tail(of text: String, limit: Int = 110) -> String {
        guard text.count > limit else { return text }
        let cut = text.suffix(limit)
        guard let space = cut.firstIndex(of: " ") else { return "…" + cut }
        return "…" + cut[cut.index(after: space)...]
    }
}

/// One speech model as the window lists it.
struct ModelRow: Identifiable, Equatable {
    enum Activity: Equatable {
        case idle
        case checking(Double)
        case downloading(Double)
        case verifying
        case verified
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .checking, .downloading, .verifying: true
            case .idle, .verified, .failed: false
            }
        }
    }
    let component: ModelStore.Component
    var totalBytes: Int64
    var missingBytes: Int64
    var activity: Activity = .idle
    var id: String { component.rawValue }
    var installed: Bool { missingBytes == 0 }
}

/// The last text, kept in memory until the next dictation or until the app quits.
struct LastDictation: Equatable {
    let text: String
    let note: String
    let pasted: Bool
}

/// Facts about the three models that the model store does not carry.
enum ModelFacts {
    static func summary(_ component: ModelStore.Component) -> String {
        switch component {
        case .streaming: "English only. Text appears while you speak."
        case .whisper: "Multilingual. Text follows about a second behind your voice."
        case .finalSpeech: "Optional. Writes the whole text again when you finish, in 25 European languages. It runs together with Nemotron, so ticking it selects Nemotron."
        default: ""
        }
    }

    static func licence(_ component: ModelStore.Component) -> String {
        switch component {
        case .streaming: "NVIDIA Open Model License, which is not an open-source licence"
        case .whisper: "MIT"
        case .finalSpeech: "CC BY 4.0"
        default: "see THIRD-PARTY.md"
        }
    }

    static func source(_ component: ModelStore.Component) -> String {
        switch component {
        case .streaming: "FluidInference/nemotron-speech-streaming-en-0.6b-coreml"
        case .whisper: "argmaxinc/whisperkit-coreml"
        case .finalSpeech: "FluidInference/parakeet-ultra-coreml"
        default: "huggingface.co"
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
                               : String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }
}
