import Foundation
import AVFoundation
import CoreML
import FluidAudio
import HushbatDictationCore
@preconcurrency import WhisperKit

/// Emitted in order around the real integrity check and local model load.
/// A preparation event says the files passed verification, never that inference is ready.
public enum SpeechLoadStage: Equatable, Sendable {
    case verifying(ModelStore.Component)
    case preparing(ModelStore.Component)
}

/// What is known about one local model. A failed load keeps its reason.
public enum LoadedModel<Model> {
    case notLoaded
    case loading
    case ready(Model)
    case repairRequired(String)
    case unavailable(String)

    public var model: Model? {
        if case .ready(let model) = self { return model }
        return nil
    }

    public var readiness: ModelReadiness {
        switch self {
        case .notLoaded: .notLoaded
        case .loading: .loading
        case .ready: .ready
        case .repairRequired(let message): .repairRequired(message)
        case .unavailable(let message): .unavailable(message)
        }
    }

    public static func failure(_ error: any Error) -> Self {
        if let repair = error as? ModelStore.RepairRequired {
            return .repairRequired(repair.localizedDescription)
        }
        return .unavailable(error.localizedDescription)
    }
}

/// One stretch of recognized speech in a clip. `pieces` are the recognizer's own
/// words or tokens with their start times, nil when it reported none.
public struct TimedSpeech: Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    public let pieces: [(piece: String, start: Double)]?
    public let language: String
}

/// Speech models are loaded only from their hash-verified folders and never downloaded here.
/// The caller drains a cancelled job before starting another. Model access is actor-isolated.
public actor SpeechRecognition {
    private var speech: LoadedModel<WhisperKit> = .notLoaded
    private var streaming: LoadedModel<StreamingNemotronAsrManager> = .notLoaded
    private var finalSpeech: LoadedModel<AsrManager> = .notLoaded

    public var whisperReadiness: ModelReadiness { speech.readiness }
    public var streamingReadiness: ModelReadiness { streaming.readiness }
    public var finalSpeechReadiness: ModelReadiness { finalSpeech.readiness }
    public var whisperAvailable: Bool { whisperReadiness.isReady }
    public var streamingAvailable: Bool { streamingReadiness.isReady }
    public var whisperLoadError: String? { whisperReadiness.message }
    public var streamingLoadError: String? { streamingReadiness.message }
    public var isLoading: Bool {
        whisperReadiness == .loading || streamingReadiness == .loading || finalSpeechReadiness == .loading
    }

    public init() {}

    public func load(store: ModelStore, only selectedEngine: SpeechEngine? = nil,
                     finalTextModel: FinalTextModel = .live, includeLanguageModel: Bool = true,
                     progress: @MainActor @Sendable (SpeechLoadStage) -> Void = { _ in }) async throws {
        guard !isLoading else {
            throw LocalFlowError.message("A local model is already loading.")
        }
        try Task.checkCancellation()
        finalSpeech = .notLoaded
        // Manual setups retain multilingual detection. Only the explicit
        // English-only preset opts out of loading the auxiliary recognizer.
        if selectedEngine == .nemotron, !includeLanguageModel || !store.filesPresent(component: .whisper) { speech = .notLoaded }
        else {
        speech = .loading
        do {
            try await verifyForLoading(.whisper, store: store, progress: progress)
            // Preflight the exact local tokenizer before the SDK can take its Hub fallback.
            _ = try await AutoTokenizerWrapper.from(modelFolder: store.speechFolder)
            try Task.checkCancellation()
            let model = try await WhisperKit(WhisperKitConfig(
                modelFolder: store.speechFolder.path,
                tokenizerFolder: store.speechFolder,
                verbose: false,
                logLevel: .none,
                prewarm: false,
                load: true,
                download: false
            ))
            try Task.checkCancellation()
            speech = .ready(model)
        } catch {
            if error is CancellationError || Task.isCancelled {
                speech = .notLoaded
                throw CancellationError()
            }
            speech = .failure(error)
        }
        }

        try Task.checkCancellation()
        if selectedEngine == .whisper { streaming = .notLoaded }
        else {
        streaming = .loading
        do {
            try await verifyForLoading(.streaming, store: store, progress: progress)
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuAndNeuralEngine
            let model = StreamingNemotronAsrManager(configuration: configuration, requestedChunkSize: .ms560)
            // This overload only loads our hash-verified directory. Never call the
            // SDK's download/recovery overloads from inference.
            try await model.loadModels(from: store.streamingFolder)
            try Task.checkCancellation()
            streaming = .ready(model)
        } catch {
            if error is CancellationError || Task.isCancelled {
                streaming = .notLoaded
                throw CancellationError()
            }
            streaming = .failure(error)
        }
        }

        let requested = FinalTextPlan.resolve(engine: selectedEngine ?? .nemotron, setting: finalTextModel, finalModelReady: true)
        if requested == .parakeetUltra {
            finalSpeech = .loading
            do {
                try await verifyForLoading(.finalSpeech, store: store, progress: progress)
                let models = try AsrModels.loadLocal(from: store.finalSpeechFolder, version: .ultra)
                try Task.checkCancellation()
                finalSpeech = .ready(AsrManager(models: models))
            } catch {
                if error is CancellationError || Task.isCancelled {
                    finalSpeech = .notLoaded
                    throw CancellationError()
                }
                finalSpeech = .failure(error)
            }
        }
        guard whisperAvailable || streamingAvailable else {
            throw LocalFlowError.message(["No local speech engine is ready.", whisperLoadError, streamingLoadError]
                .compactMap { $0 }.joined(separator: " "))
        }
    }

    private func verifyForLoading(_ component: ModelStore.Component, store: ModelStore,
                                  progress: @MainActor @Sendable (SpeechLoadStage) -> Void) async throws {
        try Task.checkCancellation()
        await progress(.verifying(component))
        try store.verify(component: component)
        try Task.checkCancellation()
        await progress(.preparing(component))
        try Task.checkCancellation()
    }

    /// One whole-clip decode with session-local decoder state.
    public func transcribeFinal(_ samples: [Float]) async throws -> String {
        try Task.checkCancellation()
        guard let model = finalSpeech.model else {
            throw LocalFlowError.message("Parakeet Ultra: " + (finalSpeechReadiness.message ?? "Model unavailable."))
        }
        var state = try TdtDecoderState(decoderLayers: AsrModelVersion.ultra.decoderLayers)
        let result = try await model.transcribe(samples, decoderState: &state)
        try Task.checkCancellation()
        return TextPolicy.normalized(result.text)
    }

    /// A public authored fixture, no microphone, history or clipboard access.
    /// This measures warm batch throughput, not live release-to-paste latency.
    public func benchmark(using recognizer: SpeechEngine) async throws -> DeviceBenchmark {
        guard let url = Bundle.module.url(forResource: "device-check", withExtension: "aiff") else {
            throw LocalFlowError.message("The packaged speech test is missing.")
        }
        let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: url.path)
        guard !samples.isEmpty else { throw LocalFlowError.message("The packaged speech test is empty.") }
        let buffer = LiveAudioBuffer()
        buffer.append(samples)
        buffer.finish()
        let started = ProcessInfo.processInfo.systemUptime
        let text = try await transcribeLive(buffer, using: recognizer) { _ in }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let expected = "this is a local dictation test please review the project notes tomorrow".split(separator: " ").map(String.init)
        return .init(engine: recognizer, audioSeconds: Double(samples.count) / 16_000,
                     recognitionSeconds: elapsed, sampleMatched: words == expected)
    }

    /// One bounded 16 kHz mono clip in `language`, with the time each piece of text starts
    /// where the recognizer reports it. The streaming model writes English only.
    public func transcribeTimed(samples: [Float], using engine: SpeechEngine,
                                language: String) async throws -> [TimedSpeech] {
        let duration = Double(samples.count) / 16_000
        switch engine {
        case .whisper:
            guard let speech = speech.model else {
                throw LocalFlowError.message("Whisper is needed for \(SpokenLanguage.name(language)) and is not loaded. "
                    + (whisperLoadError ?? "Check the speech models in Settings."))
            }
            let cancellation = DecodeCancellation()
            let results = try await withTaskCancellationHandler {
                try await speech.transcribe(audioArray: samples, decodeOptions: DecodingOptions(
                    task: .transcribe, language: language, temperature: 0, temperatureFallbackCount: 2,
                    usePrefillPrompt: true, detectLanguage: false, skipSpecialTokens: true, withoutTimestamps: false,
                    wordTimestamps: true, suppressBlank: true,
                    compressionRatioThreshold: Repetition.limit(language), concurrentWorkerCount: 1
                )) { _ in cancellation.isCancelled ? false : nil }
            } onCancel: { cancellation.cancel() }
            try Task.checkCancellation()
            return results.flatMap(\.segments).compactMap { segment in
                let text = TextPolicy.normalized(segment.text)
                guard !text.isEmpty else { return nil }
                let start = min(duration, max(0, Double(segment.start)))
                let pieces = segment.words.map { words in
                    words.map { (piece: $0.word, start: min(duration, max(start, Double($0.start)))) }
                }
                return .init(start: start, end: min(duration, max(start, Double(segment.end))), text: text,
                             pieces: pieces, language: language)
            }
        case .nemotron:
            guard let streaming = streaming.model else { throw LocalFlowError.message(streamingLoadError ?? "Streaming speech is not loaded.") }
            await streaming.reset()
            do {
                try await streaming.processSamples(Array(repeating: 0, count: 1_280))
                for start in stride(from: 0, to: samples.count, by: 8_960) {
                    try Task.checkCancellation()
                    try await streaming.processSamples(Array(samples[start..<min(samples.count, start + 8_960)]))
                }
                let result = try await streaming.finishWithTokenTimings()
                try Task.checkCancellation()
                await streaming.reset()
                let text = TextPolicy.normalized(result.text)
                guard !text.isEmpty else { return [] }
                let start = min(duration, max(0, (result.timings.first?.startTime ?? 0.08) - 0.08))
                let end = min(duration, max(start, (result.timings.last?.endTime ?? duration + 0.08) - 0.08))
                let pieces = result.timings.map { (piece: $0.token, start: min(end, max(start, $0.startTime - 0.08))) }
                return [.init(start: start, end: end, text: text, pieces: pieces, language: SpokenLanguage.english)]
            } catch {
                await streaming.reset()
                throw error
            }
        }
    }

    public func transcribe(audio: URL) async throws -> String {
        guard let speech = speech.model else { throw LocalFlowError.message(whisperLoadError ?? "Speech model is not loaded.") }
        try Task.checkCancellation()
        let samples = try AudioProcessor.loadAudioAsFloatArray(fromPath: audio.path)
        // Whisper can hallucinate a short word from an entirely silent recording.
        // Require one 100 ms frame above -60 dBFS before decoding, keeping quiet speech.
        guard !samples.isEmpty,
              EnergyVAD(energyThreshold: 0.001).voiceActivity(in: samples).contains(true) else { return "" }
        try Task.checkCancellation()
        let results = try await decode(samples, with: speech, timestamps: false)
        try Task.checkCancellation()
        return TextPolicy.normalized(results.map(\.text).joined(separator: " "))
    }

    /// Whisper detects the spoken language and writes it untranslated. The limit for repeated text follows the
    /// language it reports: `heard` is what it reported for this recording before, and a passage in
    /// another language that the limit may have spoiled is read once more.
    private func decode(_ samples: [Float], with speech: WhisperKit, timestamps: Bool, heard: String? = nil,
                        callback: TranscriptionCallback? = nil) async throws -> [TranscriptionResult] {
        func read(_ limit: Float) async throws -> [TranscriptionResult] {
            try await speech.transcribe(audioArray: samples, decodeOptions: DecodingOptions(
                task: .transcribe, language: nil, temperature: 0, temperatureFallbackCount: 2,
                detectLanguage: true, skipSpecialTokens: true, withoutTimestamps: !timestamps,
                suppressBlank: true, compressionRatioThreshold: limit, concurrentWorkerCount: 1
            ), callback: callback)
        }
        let limit = Repetition.limit(heard)
        let results = try await read(limit)
        try Task.checkCancellation()
        guard let language = results.first?.language, Repetition.limit(language) != limit,
              Repetition.mayHaveSpoiled(results.flatMap(\.segments)) else { return results }
        return try await read(Repetition.limit(language))
    }

    /// One decode at a time, coalescing incoming audio rather than queueing old
    /// snapshots. Release always flushes the last samples, even below the cadence.
    public func transcribeLive(
        _ buffer: LiveAudioBuffer,
        using engine: SpeechEngine = .nemotron,
        onUpdate: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        switch engine {
        case .nemotron: return try await transcribeStreaming(buffer, onUpdate: onUpdate)
        case .whisper: return try await transcribeWhisperLive(buffer, onUpdate: onUpdate)
        }
    }

    private func transcribeStreaming(
        _ buffer: LiveAudioBuffer,
        onUpdate: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        guard let streaming = streaming.model else {
            throw LocalFlowError.message(streamingLoadError ?? "The streaming model is not loaded. Select Whisper or run model setup.")
        }
        await streaming.reset()
        do {
            // One virtual 80 ms preamble conditions the start boundary. Without
            // it, authored no-lead-in fixtures lost short opening words (The/Is).
            // This is processed immediately, not a wall-clock recording delay;
            // it is never counted as captured speech or recording duration.
            try await streaming.processSamples(Array(repeating: 0, count: 1_280))
            var consumed = 0
            while true {
                try Task.checkCancellation()
                let status = buffer.status()
                if case .failed(let message) = status.state { throw LocalFlowError.message(message) }
                guard status.state != .cancelled else { throw CancellationError() }
                if status.hasSpeech, status.sampleCount > consumed {
                    // Empty only if cancellation cleared the buffer; the checks below end the session.
                    let fresh = buffer.samples(in: consumed..<status.sampleCount)
                    if !fresh.isEmpty { try await streaming.processSamples(fresh) }
                    consumed += fresh.count
                }
                try Task.checkCancellation()
                if status.state == .finished {
                    let final = status.hasSpeech ? try await streaming.finish() : ""
                    try Task.checkCancellation()
                    let current = buffer.status().state
                    guard current != .cancelled else { throw CancellationError() }
                    if case .failed(let message) = current { throw LocalFlowError.message(message) }
                    await streaming.reset()
                    return TextPolicy.normalized(final)
                }
                // The SDK's process() returns an empty string; partials have their
                // own accessor. Poll unchanged text too, so the caller can debounce.
                await onUpdate(TextPolicy.normalized(await streaming.getPartialTranscript()))
                try await Task.sleep(for: .milliseconds(40))
            }
        } catch {
            // No cache/audio state survives a failed or cancelled session.
            await streaming.reset()
            throw error
        }
    }

    private func transcribeWhisperLive(
        _ buffer: LiveAudioBuffer,
        onUpdate: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        guard let speech = speech.model else { throw LocalFlowError.message(whisperLoadError ?? "Speech model is not loaded.") }
        var transcript = StreamingTranscript()
        var heard: String?
        var decodedCount = 0
        var observedCount = 0
        while true {
            try Task.checkCancellation()
            let status = buffer.status()
            if case .failed(let message) = status.state { throw LocalFlowError.message(message) }
            guard status.state != .cancelled else { throw CancellationError() }
            let final = status.state == .finished
            let recognitionCount = status.recognitionSampleCount
            if final && recognitionCount == decodedCount {
                transcript.finish()
                return transcript.text
            }
            // No backlog: at most one decode for each second of newly available audio.
            if !final && (status.sampleCount - observedCount < LiveAudioBuffer.sampleRate || recognitionCount == decodedCount) {
                try await Task.sleep(for: .milliseconds(80))
                continue
            }
            let offset = min(recognitionCount, Int(transcript.confirmedEnd * 16_000))
            let samples = buffer.samples(in: offset..<recognitionCount)
            let startTime = Float(offset) / 16_000
            let audioEnd = Float(recognitionCount) / 16_000
            var segments: [StreamingTranscript.Segment] = []
            // Keep the same quiet-speech/silence boundary as the file path.
            if !samples.isEmpty,
               EnergyVAD(energyThreshold: 0.001).voiceActivity(in: samples).contains(true) {
                let sampleCount = recognitionCount
                let results = try await decode(samples, with: speech, timestamps: true, heard: heard) { _ in
                    let current = buffer.status()
                    if current.state == .cancelled { return false }
                    if case .failed = current.state { return false }
                    // Give release priority over decoding an obsolete partial window.
                    if !final && current.state == .finished && current.recognitionSampleCount > sampleCount { return false }
                    return nil
                }
                heard = results.first?.language ?? heard
                segments = results.flatMap(\.segments).map {
                    .init(start: startTime + $0.start, end: min(audioEnd, startTime + $0.end), text: $0.text)
                }
            }
            try Task.checkCancellation()
            let current = buffer.status()
            if case .failed(let message) = current.state { throw LocalFlowError.message(message) }
            guard current.state != .cancelled else { throw CancellationError() }
            if !final && current.state == .finished && current.recognitionSampleCount > recognitionCount {
                // An early-stopped partial is never committed or shown as final.
                continue
            }
            transcript.update(segments, audioEnd: audioEnd, final: final)
            decodedCount = recognitionCount
            observedCount = status.sampleCount
            if final { return transcript.text }
            await onUpdate(transcript.text)
        }
    }

    /// The spoken language of up to the first 30 seconds of `samples`, from Whisper.
    /// Nil when Whisper is not loaded.
    public func detectSpokenLanguage(_ samples: [Float]) async throws -> (code: String, probability: Double)? {
        guard let speech = speech.model else { return nil }
        try Task.checkCancellation()
        let detected = try await speech.detectLangauge(audioArray: Array(samples.prefix(30 * 16_000)))
        try Task.checkCancellation()
        // WhisperKit reports the chosen language's log probability.
        let value = Double(detected.langProbs[detected.language] ?? -.infinity)
        return (detected.language, value <= 0 ? exp(value) : min(1, value))
    }
}

/// Whisper calls a text repetitive when its tokens compress more than this, and reads the audio again
/// less strictly. Ordinary Hindi takes so many tokens a word that it passes the usual limit without
/// repeating anything, and the second reading was the broken one.
enum Repetition {
    static let usual: Float = 2.4

    static func limit(_ language: String?) -> Float { language == "hi" ? 3 : usual }

    /// Whether another limit could have given another text: it was read again, or came above the usual one.
    static func mayHaveSpoiled(_ segments: [TranscriptionSegment]) -> Bool {
        segments.isEmpty || segments.contains { $0.temperature > 0 || $0.compressionRatio > usual }
    }
}

private final class DecodeCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

private extension StreamingNemotronAsrManager {
    /// Construct the non-Sendable AV buffer on the actor that consumes it.
    func processSamples(_ samples: [Float]) async throws {
        guard !samples.isEmpty else { return }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                         channels: 1, interleaved: false),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let data = pcm.floatChannelData?[0] else {
            throw LocalFlowError.message("Could not prepare streaming audio.")
        }
        pcm.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { data.update(from: $0.baseAddress!, count: samples.count) }
        _ = try await process(audioBuffer: pcm)
    }
}
