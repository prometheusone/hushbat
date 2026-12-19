// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import HushbatDictationCore
import HushbatDictationKit

/// Everything the app remembers between launches. Read once at start, saved on every change.
struct Settings: Equatable {
    var speech: SpeechEngine
    var finalText: FinalTextModel
    /// Nil follows the system's input device.
    var microphoneUID: String?
    var shortcut: HoldShortcut
    var behavior: KeyboardActivationBehavior
    var middleMouse: Bool
    /// False until the person picks a recognizer; until then the app picks one that is installed.
    var recognizerChosen: Bool

    init(defaults: UserDefaults) {
        let selection = SpeechModelSelection(defaults: defaults)
        speech = selection.speech
        finalText = selection.finalText
        recognizerChosen = defaults.string(forKey: "speechEngine") != nil
        microphoneUID = defaults.string(forKey: "microphoneUID")
        shortcut = HoldShortcut(rawValue: defaults.string(forKey: "shortcut") ?? "") ?? .controlOptionSpace
        behavior = KeyboardActivationBehavior(rawValue: defaults.string(forKey: "shortcutBehavior") ?? "") ?? .hold
        middleMouse = defaults.bool(forKey: "middleMouse")
    }

    func save(in defaults: UserDefaults) {
        if recognizerChosen { SpeechModelSelection.manual(speech, finalText).save(in: defaults) }
        defaults.set(microphoneUID, forKey: "microphoneUID")
        defaults.set(shortcut.rawValue, forKey: "shortcut")
        defaults.set(behavior.rawValue, forKey: "shortcutBehavior")
        defaults.set(middleMouse, forKey: "middleMouse")
    }

    /// The recognizer of a first launch: one that is already on disk, else the suggestion for this Mac.
    static func firstRecognizer(installed: Set<SpeechEngine>, suggested: SpeechEngine) -> SpeechEngine {
        if installed.contains(suggested) { return suggested }
        return installed.first ?? suggested
    }

    var liveComponent: ModelStore.Component { speech == .nemotron ? .streaming : .whisper }

    /// Parakeet Ultra rewrites the text only behind the streaming recognizer.
    var wantsFinalModel: Bool {
        FinalTextPlan.resolve(engine: speech, setting: finalText, finalModelReady: true) == .parakeetUltra
    }

    var microphone: AudioInputSelection { AudioInputSelection(deviceUID: microphoneUID) }

    var activation: ActivationConfiguration {
        ActivationConfiguration(keyboard: KeyboardBinding(chord: KeyboardChord(legacy: shortcut), behavior: behavior),
                                mouse: middleMouse ? try? MouseBinding() : nil)
    }

    /// How to start, as one sentence for the window and the menu.
    var instruction: String {
        switch behavior {
        case .hold: "Hold \(shortcut.glyphs), speak, and let go."
        case .toggle: "Press \(shortcut.glyphs), speak, and press it again."
        }
    }
}
