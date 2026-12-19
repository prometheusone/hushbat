import AVFoundation
import FluidAudio
import Foundation
import HushbatDictationCore
import HushbatDictationKit
import WhisperKit
import os

/// A small command-line front end to the packages: look at this Mac, install a speech
/// model, transcribe an audio file, and dictate from the microphone into the terminal.
/// Only `listen` opens the microphone. Nothing here pastes or keeps audio.
@main
struct Hushbat {
    static func main() async {
        // Keep the libraries' progress lines, which can contain transcript text, off the terminal.
        AppLogger.minimumLevel = .warning
        var arguments = Array(CommandLine.arguments.dropFirst())
        guard !arguments.isEmpty else { print(usage); return }
        let command = arguments.removeFirst()
        do {
            let options = try Options(arguments)
            switch command {
            case "doctor": try doctor(options)
            case "models": try models(options)
            case "install": try await install(options)
            case "verify": try verify(options)
            case "transcribe": try await transcribe(options)
            case "listen": try await listen(options)
            case "microphones": try await microphones()
            case "help", "--help", "-h": print(usage)
            default: throw Failure("Unknown command \"\(command)\".\n\n\(usage)")
            }
        } catch {
            FileHandle.standardError.write(Data("hushbat: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static let usage = """
    hushbat: local speech recognition from the Hushbat Open packages

    USAGE
      hushbat doctor                      What this Mac can run and which models to install
      hushbat models                      The speech models, their size and whether they are installed
      hushbat install <model> --yes       Download one model and check every file against its hash
      hushbat verify [<model>]            Re-check installed files against their hashes
      hushbat transcribe <audio file>     Transcribe a recording on this Mac
      hushbat listen                      Dictate from the microphone; Return stops, the text is printed
      hushbat microphones                 The microphones this Mac offers

    MODELS
      whisper     Whisper large-v3-turbo. Any language, written as spoken.
      streaming   Nemotron. English, live text while speaking.
      final       Parakeet Ultra. 25 European languages, for the final text.

    OPTIONS
      --models <folder>     Model folder. Default: \(ModelLocation.defaultURL.path)
      --engine <name>       transcribe, listen: whisper or streaming.
                            Default: whisper for a file, streaming for the microphone, when installed.
      --final-text          With --engine streaming, let Parakeet Ultra write the text.
      --language <code>     transcribe: skip detection and use this language (en, nl, de, ...).
                            doctor: the language you will speak. Default: this Mac's language.
      --times               transcribe: print the start and end of each stretch of speech.
      --live                transcribe: with --engine streaming, print the text as it grows.
      --microphone <name>   listen: a microphone by (part of) its name. Default: the system's input.
      --seconds <n>         listen: stop by itself after this many seconds.
      --yes                 install: confirm the download.
    """

    // MARK: Commands

    static func doctor(_ options: Options) throws {
        let mac = DeviceProbe.current()
        let language = options.language ?? Locale.current.language.languageCode?.identifier
        print("Mac         \(mac.chip), \(Int(mac.memoryGiB.rounded())) GB"
            + (mac.appleSilicon ? ", Apple silicon" : ", not Apple silicon") + (mac.metalAvailable ? ", Metal" : ", no Metal"))
        let speech = mac.speech
        print("Speech      \(speech.fit.rawValue)" + (speech.fit == .estimated ? "" : ". \(speech.explanation)"))
        print("Language    \(language.map { "\(SpokenLanguage.name($0)) (\($0))" } ?? "unknown")")
        guard let preset = LocalModelPreset.recommended(for: mac, language: language) else {
            print("Suggested   none: the speech engines need an Apple silicon Mac with Metal and 8 GB.")
            return
        }
        let store = try ModelStore(root: options.modelFolder)
        let inventory = store.inventory()
        let components = SpeechModelSelection.preset(preset).components
        print("Suggested   \(preset.rawValue): \(components.map(name).joined(separator: " + "))")
        for component in components {
            guard let row = inventory[component] else { continue }
            let state = row.missingBytes == 0 ? "installed" : "missing, run: hushbat install \(name(component)) --yes"
            print("            \(pad(row.title, 40)) \(pad(size(row.totalBytes), 9)) \(state)")
        }
        print("Models in   \(store.root.path)")
    }

    static func models(_ options: Options) throws {
        let store = try ModelStore(root: options.modelFolder)
        let inventory = store.inventory()
        print("\(pad("MODEL", 11)) \(pad("WHAT IT IS", 40)) \(pad("SIZE", 9)) STATE")
        for component in speechComponents {
            guard let row = inventory[component] else { continue }
            let state = row.missingBytes == 0 ? "installed" : row.missingBytes == row.totalBytes
                ? "not installed" : "incomplete, \(size(row.missingBytes)) missing"
            print("\(pad(name(component), 11)) \(pad(row.title, 40)) \(pad(size(row.totalBytes), 9)) \(state)")
        }
        print("\nFolder: \(store.root.path)")
        print("Sizes are downloads. \"installed\" means the files are there with the right size;")
        print("hushbat verify reads every file and checks its SHA-256.")
    }

    static func install(_ options: Options) async throws {
        let component = try options.component(required: true)!
        let store = try ModelStore(root: options.modelFolder)
        let bytes = store.downloadBytes(component: component)
        print("\(name(component)): \(size(bytes)) from huggingface.co into \(store.root.path)")
        print("Licence: \(licence(component))")
        guard options.flags.contains("--yes") else {
            throw Failure("Nothing was downloaded. Read the licence, then run this again with --yes.")
        }
        try await store.install(component: component) { fraction, step in
            let label = switch step {
            case .checking: "checking  "
            case .downloading: "downloading"
            case .verified: "verified  "
            }
            print("\r\(label) \(String(format: "%3.0f", fraction * 100)) %", terminator: "")
            fflush(stdout)
        }
        print("\rinstalled and verified.   ")
    }

    static func verify(_ options: Options) throws {
        let store = try ModelStore(root: options.modelFolder)
        let chosen = try options.component(required: false)
        for component in chosen.map({ [$0] }) ?? speechComponents where store.filesPresent(component: component) || chosen != nil {
            let started = Date()
            try store.verify(component: component)
            print("\(pad(name(component), 11)) every file matches its hash (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)")
        }
    }

    static func transcribe(_ options: Options) async throws {
        guard let path = options.positional.first else { throw Failure("Give an audio file: hushbat transcribe recording.wav") }
        let file = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: file.path) else { throw Failure("No file at \(file.path).") }
        let (recognition, engine, finalText) = try await loadSpeech(options, preferred: .whisper)
        var clock = Date()

        let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: file.path)
        let audioSeconds = Double(samples.count) / Double(LiveAudioBuffer.sampleRate)
        clock = Date()
        var language = options.language
        let text: String
        if options.flags.contains("--times") {
            if engine == .whisper, language == nil {
                language = try await recognition.detectSpokenLanguage(samples)?.code
            }
            let spans = try await recognition.transcribeTimed(samples: samples, using: engine,
                                                              language: language ?? SpokenLanguage.english)
            text = spans.map { String(format: "[%6.2f - %6.2f] ", $0.start, $0.end) + $0.text }.joined(separator: "\n")
        } else if engine == .whisper {
            if let language {
                text = try await recognition.transcribeTimed(samples: samples, using: .whisper, language: language)
                    .map(\.text).joined(separator: " ")
            } else {
                if let detected = try await recognition.detectSpokenLanguage(samples) {
                    note("language: \(SpokenLanguage.name(detected.code)) (\(String(format: "%.2f", detected.probability)))")
                }
                text = try await recognition.transcribe(audio: file)
            }
        } else {
            // The same path a dictation takes: audio arrives in a buffer and text grows.
            let buffer = LiveAudioBuffer()
            buffer.append(samples)
            buffer.finish()
            let live = options.flags.contains("--live")
            let streamed = try await recognition.transcribeLive(buffer, using: .nemotron) { partial in
                if live, !partial.isEmpty { note("… \(partial)") }
            }
            text = finalText ? try await recognition.transcribeFinal(samples) : streamed
        }
        let elapsed = Date().timeIntervalSince(clock)
        print(text)
        note(String(format: "%.1f s of audio in %.2f s (%.0fx real time), %@", audioSeconds, elapsed,
                    audioSeconds / max(elapsed, 0.001), engineName(engine, finalText: finalText)))
        if engine == .nemotron, samples.count > LiveAudioBuffer.maximumSamples {
            note("the streaming buffer holds five minutes; the rest of this file was not read")
        }
    }

    static func microphones() async throws {
        for device in try await AudioCapture().availableDevices() {
            print("\(device.isSystemDefault ? "*" : " ") \(device.name)")
        }
        note("* is the system's input. Choose another with: hushbat listen --microphone \"part of its name\"")
    }

    /// One dictation without the shortcut and the paste: the microphone fills a buffer, the
    /// recognizer reads it while it fills, Return ends it and the text is printed.
    static func listen(_ options: Options) async throws {
        let limit = options.seconds
        let capture = AudioCapture()
        var selection = AudioInputSelection.systemDefault
        if let wanted = options.values["--microphone"] {
            guard let device = try await capture.availableDevices()
                .first(where: { $0.name.localizedCaseInsensitiveContains(wanted) }) else {
                throw Failure("No microphone has \"\(wanted)\" in its name. Run: hushbat microphones")
            }
            selection = AudioInputSelection(deviceUID: device.uid)
        }
        // macOS asks once, for the terminal app this runs in.
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw Failure("The microphone is not allowed. Allow your terminal app under System Settings, Privacy & Security, Microphone, then start it again.")
        }
        let (recognition, engine, finalText) = try await loadSpeech(options, preferred: .nemotron)

        let session = UUID()
        let buffer = try await capture.start(sessionID: session, selection: selection)
        let device = await capture.diagnostics(for: session)?.deviceName ?? "the microphone"
        note("listening on \(device). Press Return to finish, Control-C to throw it away.")

        // The last text shown, for the case where the recognizer's last pass comes back empty.
        let preview = OSAllocatedUnfairLock(initialState: ListenPreview())
        let terminal = isatty(STDERR_FILENO) != 0
        let live = Task {
            try await recognition.transcribeLive(buffer, using: engine) { partial in
                let line = preview.withLock { $0.receive(partial, terminalWidth: terminal ? terminalWidth() : nil) }
                guard let line else { return }
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
        let returnPressed = OSAllocatedUnfairLock(initialState: false)
        Thread.detachNewThread {
            // With --seconds, an input that is not a keyboard (a pipe) must not end the recording.
            if readLine() != nil || limit == nil { returnPressed.withLock { $0 = true } }
        }
        let started = Date()
        while !returnPressed.withLock({ $0 }), buffer.status().state == .recording,
              limit.map({ Date().timeIntervalSince(started) < $0 }) ?? true {
            try await Task.sleep(for: .milliseconds(30))
        }
        let released = Date()
        let stop = await capture.stop(sessionID: session)
        let liveText: String
        do { liveText = try await live.value } catch {
            await capture.cancel(sessionID: session)
            throw error
        }
        var finalPass: DictationText.FinalPass?
        if finalText {
            do { finalPass = .text(try await recognition.transcribeFinal(buffer.snapshot().samples)) }
            catch { finalPass = .failed(reason: error.localizedDescription) }
        }
        if terminal { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
        if case .incomplete(let reason) = stop { note(reason.message) }
        let spoken = Double(buffer.status().sampleCount) / Double(LiveAudioBuffer.sampleRate)
        switch DictationText.choose(live: liveText, shown: preview.withLock { $0.last }, final: finalPass, recognizer: engine) {
        case .noSpeech:
            let loudest = buffer.peaks(from: 0, window: WaveformScale.window).peaks.max() ?? 0
            note(String(format: "No speech in %.1f s from %@ (loudest sample %.3f of 1). Is it the right microphone? Run: hushbat microphones",
                        spoken, device, loudest))
        case .text(let text, _):
            print(text)
            note(String(format: "%.1f s of speech, text %.2f s after you finished, %@", spoken,
                        Date().timeIntervalSince(released), engineName(engine, finalText: finalText)))
        }
    }

    /// The engine the options ask for, loaded from the hash-checked folder.
    static func loadSpeech(_ options: Options, preferred: SpeechEngine) async throws
        -> (recognition: SpeechRecognition, engine: SpeechEngine, finalText: Bool) {
        let store = try ModelStore(root: options.modelFolder)
        let other: SpeechEngine = preferred == .whisper ? .nemotron : .whisper
        let engine: SpeechEngine = switch options.values["--engine"] {
        case "whisper": .whisper
        case "streaming": .nemotron
        case nil: store.filesPresent(component: preferred == .whisper ? .whisper : .streaming) ? preferred : other
        case let other?: throw Failure("Unknown engine \"\(other)\". Use whisper or streaming.")
        }
        let finalText = options.flags.contains("--final-text")
        if finalText, engine == .whisper { throw Failure("--final-text goes with --engine streaming.") }
        let needed: [ModelStore.Component] = (engine == .whisper ? [.whisper] : [.streaming]) + (finalText ? [.finalSpeech] : [])
        for component in needed where !store.filesPresent(component: component) {
            throw Failure("The \(name(component)) model is not installed. Run: hushbat install \(name(component)) --yes")
        }
        let recognition = SpeechRecognition()
        let clock = Date()
        try await recognition.load(store: store, only: engine, finalTextModel: finalText ? .parakeetUltra : .live,
                                   includeLanguageModel: false) { stage in
            if case .verifying(let component) = stage { note("checking \(name(component)) against its hashes") }
        }
        note("models ready in \(seconds(since: clock))")
        return (recognition, engine, finalText)
    }

    static func terminalWidth() -> Int {
        var window = winsize()
        return ioctl(STDERR_FILENO, TIOCGWINSZ, &window) == 0 && window.ws_col > 0 ? Int(window.ws_col) : 80
    }

    // MARK: Helpers

    static let speechComponents = ModelStore.Component.speech

    static func name(_ component: ModelStore.Component) -> String {
        switch component {
        case .whisper: "whisper"
        case .streaming: "streaming"
        case .finalSpeech: "final"
        default: component.rawValue
        }
    }

    static func licence(_ component: ModelStore.Component) -> String {
        switch component {
        case .whisper: "MIT (argmaxinc/whisperkit-coreml, from openai/whisper-large-v3-turbo)"
        case .streaming: "NVIDIA Open Model License, which is not an open-source licence (see THIRD-PARTY.md)"
        case .finalSpeech: "CC BY 4.0 (FluidInference/parakeet-ultra-coreml)"
        default: "see THIRD-PARTY.md"
        }
    }

    static func engineName(_ engine: SpeechEngine, finalText: Bool) -> String {
        switch engine {
        case .whisper: "Whisper large-v3-turbo"
        case .nemotron: finalText ? "Nemotron, final text by Parakeet Ultra" : "Nemotron"
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.2f GB", Double(bytes) / 1e9) : String(format: "%.0f MB", Double(bytes) / 1e6)
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    static func seconds(since start: Date) -> String { String(format: "%.1f s", Date().timeIntervalSince(start)) }

    /// Progress and measurements go to standard error, so standard output is the transcript alone.
    static func note(_ text: String) {
        FileHandle.standardError.write(Data("\(text)\n".utf8))
    }
}

/// Retain the last words for final recognition even when preview output is disabled.
struct ListenPreview: Sendable {
    private(set) var last = ""

    mutating func receive(_ partial: String, terminalWidth: Int?) -> String? {
        guard partial != last, partial.contains(where: { !$0.isWhitespace }) else { return nil }
        last = partial
        guard let width = terminalWidth, width > 4 else { return nil }
        let visible = partial.suffix(width - 4).unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return "\r\u{1B}[K… " + String(visible)
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Parsed once from the command line; commands read it without re-checking.
struct Options {
    static let valued: Set<String> = ["--models", "--engine", "--language", "--microphone", "--seconds"]
    static let switches: Set<String> = ["--final-text", "--times", "--live", "--yes"]

    let seconds: Double?
    var positional: [String] = []
    var values: [String: String] = [:]
    var flags: Set<String> = []

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if Self.valued.contains(argument) {
                guard let value = rest.popFirst() else { throw Failure("\(argument) needs a value.") }
                values[argument] = value
            } else if Self.switches.contains(argument) {
                flags.insert(argument)
            } else if argument.hasPrefix("--") {
                throw Failure("Unknown option \(argument).")
            } else {
                positional.append(argument)
            }
        }
        seconds = try values["--seconds"].map { value in
            guard let seconds = Double(value), seconds.isFinite, seconds > 0 else {
                throw Failure("--seconds needs a finite number above zero.")
            }
            return seconds
        }
    }

    var modelFolder: URL? { values["--models"].map { URL(fileURLWithPath: $0, isDirectory: true) } }
    var language: String? { values["--language"] }

    func component(required: Bool) throws -> ModelStore.Component? {
        switch positional.first {
        case "whisper": return .whisper
        case "streaming": return .streaming
        case "final": return .finalSpeech
        case nil where !required: return nil
        case nil: throw Failure("Name a model: whisper, streaming or final.")
        case let other?: throw Failure("Unknown model \"\(other)\". Use whisper, streaming or final.")
        }
    }
}
