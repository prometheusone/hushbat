import Foundation

/// The audio callback writes here. While recording, readers poll `status()` and copy
/// only the range they need with `samples(in:)`: a reader that held the whole array
/// would force the next append to copy the entire recording inside the lock. All
/// mutable storage is protected by the lock, including the recording's terminal state.
public final class LiveAudioBuffer: @unchecked Sendable {
    public enum State: Equatable, Sendable { case recording, finished, cancelled, failed(String) }
    public struct Snapshot: Sendable {
        public let samples: [Float]
        public let state: State
        public let level: Double
        /// Last frame above -80 dBFS plus 300 ms of ending context. This reuse
        /// threshold is more conservative than the -60 dBFS no-speech gate so
        /// quieter final words in an otherwise audible utterance are retained.
        public let recognitionSampleCount: Int
        public let hasSpeech: Bool
    }
    /// Everything in a snapshot except the audio itself.
    public struct Status: Sendable {
        public let state: State
        public let level: Double
        public let sampleCount: Int
        public let recognitionSampleCount: Int
        public let hasSpeech: Bool
    }
    public static let sampleRate = 16_000
    public static let maximumSamples = sampleRate * 300
    private let lock = NSLock()
    private var samples: [Float] = []
    private var state: State = .recording
    private var level = 0.0
    private var lastVoiceEnd = 0
    private var frameEnergy = 0.0
    private var frameCount = 0
    private var hasSpeech = false
    /// Audio before this sample cannot count as speech; see `ignoreSpeech(forNext:)`.
    private var speechCountsFrom = 0

    public init() {}

    public func append(_ chunk: [Float]) {
        lock.lock()
        defer { lock.unlock() }
        guard state == .recording, !chunk.isEmpty else { return }
        let accepted = chunk.prefix(Self.maximumSamples - samples.count)
        var position = samples.count
        samples.append(contentsOf: accepted)
        for sample in accepted {
            position += 1
            frameCount += 1
            frameEnergy += Double(sample * sample)
            if frameCount == 1_600 {
                // A frame that began inside the ignored stretch may still hold the ready tone.
                if position - frameCount >= speechCountsFrom {
                    if frameEnergy / Double(frameCount) > 0.000_001 { hasSpeech = true }
                    if frameEnergy / Double(frameCount) > 0.000_000_01 { lastVoiceEnd = position }
                }
                frameCount = 0
                frameEnergy = 0
            }
        }
        let rms = sqrt(chunk.reduce(0.0) { $0 + Double($1 * $1) } / Double(chunk.count))
        level = max(0, min(1, (20 * log10(max(rms, 0.000_001)) + 55) / 55))
        if samples.count == Self.maximumSamples { state = .finished }
    }

    public func finish() {
        lock.lock()
        defer { lock.unlock() }
        if state == .recording { state = .finished }
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        state = .cancelled
        samples.removeAll()
        level = 0
    }

    /// The ready tone reaches the microphone through the speakers. The next `count`
    /// samples are still recorded, but alone they are not evidence that anyone spoke,
    /// so pressing and releasing without a word stays an empty dictation.
    public func ignoreSpeech(forNext count: Int) {
        lock.lock()
        defer { lock.unlock() }
        speechCountsFrom = max(speechCountsFrom, samples.count + max(0, count))
    }

    public func fail(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        if state == .recording { state = .failed(message) }
    }

    /// The complete recording. Prefer `status()` and `samples(in:)` while audio is still arriving.
    public func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        let status = lockedStatus()
        return Snapshot(samples: samples, state: status.state, level: status.level,
                        recognitionSampleCount: status.recognitionSampleCount, hasSpeech: status.hasSpeech)
    }

    public func status() -> Status {
        lock.lock()
        defer { lock.unlock() }
        return lockedStatus()
    }

    /// A copy of the requested samples, clamped to what exists. Cancellation empties
    /// the buffer, so a range taken from an earlier status may come back empty.
    public func samples(in range: Range<Int>) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let bounded = range.clamped(to: 0..<samples.count)
        return Array(samples[bounded])
    }

    /// The peak amplitude of each complete `window` of samples from `start`, for the
    /// live waveform. `end` is where the next call starts; an unfinished window is
    /// left for it. Nothing is stored: the caller keeps its own position.
    public func peaks(from start: Int, window: Int) -> (peaks: [Float], end: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard window > 0, start >= 0, start < samples.count else { return ([], max(0, min(start, samples.count))) }
        let complete = (samples.count - start) / window
        let peaks = (0..<complete).map { index in
            samples[(start + index * window)..<(start + (index + 1) * window)].reduce(Float(0)) { max($0, abs($1)) }
        }
        return (peaks, start + complete * window)
    }

    private func lockedStatus() -> Status {
        // The unfinished frame counts only once it started after any ignored stretch.
        let openFrame = frameCount > 0 && samples.count - frameCount >= speechCountsFrom
            ? frameEnergy / Double(frameCount) : 0
        let voiceEnd = openFrame > 0.000_000_01 ? samples.count : lastVoiceEnd
        let recognitionCount = voiceEnd == 0 ? 0 : min(samples.count, voiceEnd + 4_800)
        return Status(state: state, level: level, sampleCount: samples.count, recognitionSampleCount: recognitionCount,
                      hasSpeech: hasSpeech || openFrame > 0.000_001)
    }
}

public enum WaveformScale {
    /// Samples per waveform bar: 40 ms, so 25 bars a second.
    public static let window = 640

    /// Bar height from 0 to 1 for a peak amplitude from 0 to 1. Below -48 dBFS draws
    /// nothing and -10 dBFS already fills the bar, so ordinary speech, which peaks
    /// around -22 dBFS, sits a little above the middle with room on both sides.
    public static func height(_ peak: Float) -> Double {
        let decibels = 20 * log10(Double(max(peak, 0.000_01)))
        return pow(max(0, min(1, (decibels + 48) / 38)), 1.3)
    }
}
