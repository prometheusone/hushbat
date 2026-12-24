import Foundation
import CoreAudio
import AudioToolbox
import Darwin
@preconcurrency import AVFoundation
import HushbatDictationCore

/// Device setup and teardown must never block the main run loop's event tap.
/// Session ownership also prevents a delayed stop from touching a newer capture.
public actor AudioCapture {
    private final class Session {
        let id: UUID
        let microphone: BoundMicrophone
        let converter: LiveAudioConverter
        let buffer: LiveAudioBuffer
        let maximumHostTime: UInt64
        var diagnostics: CaptureDiagnostics
        var limitTask: Task<Void, Never>?

        init(id: UUID, microphone: BoundMicrophone, converter: LiveAudioConverter, buffer: LiveAudioBuffer,
             device: AudioInputCatalog.ResolvedDevice, selection: AudioInputSelection, purpose: CapturePurpose) {
            self.id = id
            self.microphone = microphone
            self.converter = converter
            self.buffer = buffer
            let started = mach_absolute_time()
            maximumHostTime = started + AVAudioTime.hostTime(forSeconds: 300)
            diagnostics = CaptureDiagnostics(sessionID: id, purpose: purpose, deviceUID: device.info.uid,
                deviceName: device.info.name, channel: selection.channel, startedHostTime: started)
        }
    }

    private struct CompletedCapture {
        let result: CaptureStopResult
        let diagnostics: CaptureDiagnostics
    }

    private enum State {
        case idle
        case capturing(Session)
        case draining(Session)
    }
    private var state: State = .idle
    private var lastCompleted: CompletedCapture?

    public init() {}

    public func availableDevices() throws -> [AudioInputDevice] { try AudioInputCatalog.devices().map(\.info) }

    public func status(for sessionID: UUID) -> LiveAudioBuffer.Status? {
        switch state {
        case .capturing(let session), .draining(let session):
            return session.id == sessionID ? session.buffer.status() : nil
        case .idle: return nil
        }
    }

    /// New waveform peaks of this recording since `start`; see `LiveAudioBuffer.peaks`.
    public func waveform(for sessionID: UUID, from start: Int) -> (peaks: [Float], end: Int)? {
        switch state {
        case .capturing(let session), .draining(let session):
            return session.id == sessionID ? session.buffer.peaks(from: start, window: WaveformScale.window) : nil
        case .idle: return nil
        }
    }

    public func stopResult(for sessionID: UUID) -> CaptureStopResult? {
        guard lastCompleted?.diagnostics.sessionID == sessionID else { return nil }
        return lastCompleted?.result
    }

    public func diagnostics(for sessionID: UUID) -> CaptureDiagnostics? {
        switch state {
        case .capturing(let session), .draining(let session):
            if session.id == sessionID { return session.diagnostics }
        case .idle: break
        }
        return lastCompleted?.diagnostics.sessionID == sessionID ? lastCompleted?.diagnostics : nil
    }

    /// Tests and dictation share exclusive microphone ownership.
    public func start(sessionID: UUID, selection: AudioInputSelection = .systemDefault,
                      purpose: CapturePurpose = .dictation) throws -> LiveAudioBuffer {
        try Task.checkCancellation()
        guard case .idle = state else { throw LocalFlowError.message("Recording is already active.") }
        let resolved = try AudioInputCatalog.resolve(selection)
        let buffer = LiveAudioBuffer()
        let microphone = try BoundMicrophone(resolved)
        let converter = try LiveAudioConverter(format: microphone.format, channel: selection.channel)
        do {
            try microphone.start { [weak self] pcm, when in
                converter.append(pcm, at: when, to: buffer)
                if converter.completionResult != nil {
                    Task { await self?.finishIfCompleted(sessionID: sessionID) }
                }
            } failed: { [weak self] reason in
                converter.finish(into: buffer, result: .incomplete(reason))
                Task { await self?.finishIfCompleted(sessionID: sessionID) }
            }
            try Task.checkCancellation()
        } catch {
            microphone.stop()
            buffer.cancel()
            throw error
        }
        let session = Session(id: sessionID, microphone: microphone, converter: converter, buffer: buffer,
                              device: resolved, selection: selection, purpose: purpose)
        state = .capturing(session)
        session.limitTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            await self?.maximumDurationReached(sessionID: sessionID)
        }
        return buffer
    }

    @discardableResult
    public func stop(sessionID: UUID, atHostTime physicalStopHostTime: UInt64? = nil) async -> CaptureStopResult {
        let session: Session
        switch state {
        case .capturing(let active) where active.id == sessionID:
            session = active
            let boundary = CaptureStopBoundary(acceptedHostTime: mach_absolute_time(),
                physicalStopHostTime: physicalStopHostTime, maximumCaptureHostTime: session.maximumHostTime)
            session.diagnostics.stopBoundary = boundary
            state = .draining(session)
            if case .finished = session.buffer.status().state {
                session.converter.finish(into: session.buffer, result: .incomplete(.maximumDurationReached))
            } else {
                session.converter.finishThrough(hostTime: boundary.cutoffHostTime, into: session.buffer)
            }
        case .draining(let active) where active.id == sessionID:
            session = active // Repeated stop cannot extend the tail or deadline.
        default: return stopResult(for: sessionID) ?? .cancelled
        }
        guard let boundary = session.diagnostics.stopBoundary else { return .cancelled }
        while session.converter.isDraining && mach_absolute_time() < boundary.deadlineHostTime && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        // A suspended old waiter never tears down a newer session. Cancellation
        // seals the converter immediately, including its stored terminal result.
        if Task.isCancelled { cancel(sessionID: sessionID) }
        if session.converter.isDraining {
            session.converter.finish(into: session.buffer, result: .incomplete(.drainDeadline))
        }
        finishIfCompleted(sessionID: sessionID)
        return session.converter.completionResult ?? .cancelled
    }

    private func finishIfCompleted(sessionID: UUID) {
        let session: Session
        switch state {
        case .capturing(let active), .draining(let active):
            guard active.id == sessionID else { return }
            session = active
        case .idle: return
        }
        guard let result = session.converter.completionResult else { return }
        session.limitTask?.cancel()
        session.microphone.stop()
        session.diagnostics.finishedHostTime = mach_absolute_time()
        lastCompleted = CompletedCapture(result: result, diagnostics: session.diagnostics)
        state = .idle
    }

    public func cancel(sessionID: UUID) {
        switch state {
        case .capturing(let session), .draining(let session):
            guard session.id == sessionID else { return }
            session.converter.cancel(into: session.buffer)
            finishIfCompleted(sessionID: sessionID)
        case .idle: return
        }
    }

    private func maximumDurationReached(sessionID: UUID) {
        guard case .capturing(let session) = state, session.id == sessionID else { return }
        session.converter.finish(into: session.buffer, result: .incomplete(.maximumDurationReached))
        finishIfCompleted(sessionID: sessionID)
    }
}

/// Which input of the microphone a recording hears.
///
/// USB interfaces expose independent inputs, not speaker positions. On a Focusrite Scarlett Solo the voice is on
/// input 1 and the Mac's own sound on 3 and 4. Following the louder one from buffer to buffer mixes them, so on more
/// than two inputs Automatic settles on the first input that holds a voice for 100 ms. After that it can only move to
/// a lower number: an input that holds a voice for 100 ms and is within 20 dB of the one in use over that time.
public struct InputChoice: Sendable {
    private enum State: Sendable {
        /// Chosen by hand.
        case fixed(Int)
        /// One or two channels: the louder one, buffer by buffer.
        case followsLoudest
        /// More than two inputs and no voice yet: the loudest one, buffer by buffer.
        case listening(Upcoming)
        case settled(Int, Upcoming)
    }

    /// The latest sound, kept back while an input that may take over is speaking. It is less than 100 ms, and it is
    /// empty in silence and once input 1 is in use.
    private struct Upcoming: Sendable {
        var slices: [Slice] = []
        /// For how many frames each input has been speaking without a break.
        var speaking: [Int]
    }

    private struct Slice: Sendable {
        let inputs: [[Float]]
        let energies: [Double]
        let loudestInBuffer: Int
        var frames: Int { inputs[0].count }
    }

    /// -50 dBFS. Room and preamp noise stays below it. A quieter voice never settles and is followed as the loudest.
    private static let voiceEnergy = 0.000_01
    /// 20 dB.
    private static let nearby = 0.01

    private let window: Int
    private var state: State

    /// An input chosen by hand has to exist on this microphone.
    public init(_ channel: AudioInputChannel, inputs count: Int, sampleRate: Double) {
        window = Int(sampleRate / 10)
        state = switch channel {
        case .number(let number): .fixed(number - 1)
        case .automatic where count <= 2: .followsLoudest
        case .automatic: .listening(.init(speaking: Array(repeating: 0, count: count)))
        }
    }

    /// Takes one buffer, as samples per input, and returns the sound that is certain. It follows directly on what was
    /// returned before.
    public mutating func take(_ inputs: [[Float]]) -> [Float] {
        switch state {
        case .fixed(let input): return inputs[input]
        case .followsLoudest: return inputs[Self.loudest(inputs.map { Self.energy($0[...]) })]
        case .listening, .settled: break
        }
        let frames = inputs[0].count, loudest = Self.loudest(inputs.map { Self.energy($0[...]) })
        // A buffer can last 100 ms or more. A voice is judged per 20 ms, so a click does not count as one.
        let count = max(1, Int((Double(frames) / (Double(window) / 5)).rounded()))
        var certain: [Float] = []
        for index in 0..<count {
            let part = (index * frames / count)..<((index + 1) * frames / count)
            certain += take(Slice(inputs: inputs.map { Array($0[part]) }, energies: inputs.map { Self.energy($0[part]) },
                                  loudestInBuffer: loudest))
        }
        return certain
    }

    /// The sound still kept back, for the end of a recording or a gap in it. The input in use stays.
    public mutating func rest() -> [Float] {
        switch state {
        case .fixed, .followsLoudest: return []
        case .listening(var upcoming):
            defer { state = .listening(.init(speaking: upcoming.speaking.map { _ in 0 })) }
            return Self.release(&upcoming, keeping: 0, from: nil)
        case .settled(let input, var upcoming):
            defer { state = .settled(input, .init(speaking: upcoming.speaking.map { _ in 0 })) }
            return Self.release(&upcoming, keeping: 0, from: input)
        }
    }

    private mutating func take(_ slice: Slice) -> [Float] {
        var current: Int?
        var upcoming: Upcoming
        switch state {
        case .fixed, .followsLoudest: return []
        case .listening(let value): upcoming = value
        case .settled(let input, let value): current = input; upcoming = value
        }
        upcoming.slices.append(slice)
        for input in slice.energies.indices {
            let speaks = slice.energies[input] > Self.voiceEnergy * Double(slice.frames)
            upcoming.speaking[input] = speaks ? upcoming.speaking[input] + slice.frames : 0
        }
        let levels = slice.energies.indices.map { input in upcoming.slices.reduce(0) { $0 + $1.energies[input] } }
        let speakers = (0..<(current ?? levels.count)).filter { upcoming.speaking[$0] >= window }
        if let reference = current.map({ levels[$0] }) ?? speakers.map({ levels[$0] }).max(),
           let next = speakers.first(where: { levels[$0] >= reference * Self.nearby }) {
            current = next
        }
        // Only an input that may still take over is worth waiting for.
        let waiting = upcoming.speaking[..<(current ?? levels.count)].max() ?? 0
        let certain = Self.release(&upcoming, keeping: min(waiting, window - 1), from: current)
        state = current.map { .settled($0, upcoming) } ?? .listening(upcoming)
        return certain
    }

    /// Gives up the oldest slices until at most `keeping` frames are left.
    private static func release(_ upcoming: inout Upcoming, keeping: Int, from input: Int?) -> [Float] {
        var left = upcoming.slices.reduce(0) { $0 + $1.frames }
        var released: [Float] = []
        while left > keeping {
            let slice = upcoming.slices.removeFirst()
            left -= slice.frames
            released += slice.inputs[input ?? slice.loudestInBuffer]
        }
        return released
    }

    private static func energy(_ samples: ArraySlice<Float>) -> Double { samples.reduce(0) { $0 + Double($1 * $1) } }

    private static func loudest(_ energies: [Double]) -> Int {
        energies.indices.reduce(0) { energies[$1] > energies[$0] ? $1 : $0 }
    }
}

/// AVAudioConverter is used by the input tap and its final flush. The lock owns
/// every access, including termination, so late callbacks cannot append after it.
public final class LiveAudioConverter: @unchecked Sendable {
    private enum State {
        case active(lastEnd: Double?)
        case draining(cutoff: Double, lastEnd: Double?)
        case finished(CaptureStopResult)
    }
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private let monoInputFormat: AVAudioFormat
    private let inputChannelCount: AVAudioChannelCount
    private var choice: InputChoice
    private var state: State = .active(lastEnd: nil)

    public init(format: AVAudioFormat, channel: AudioInputChannel = .automatic) throws {
        guard format.commonFormat == .pcmFormatFloat32,
              format.sampleRate > 0, format.channelCount > 0,
              let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: mono) else {
            throw LocalFlowError.message("The microphone's audio format could not be converted for dictation.")
        }
        if case .number(let number) = channel, !(1...Int(format.channelCount)).contains(number) {
            throw LocalFlowError.message("Input channel \(number) is unavailable on this microphone.")
        }
        monoInputFormat = input
        inputChannelCount = format.channelCount
        choice = InputChoice(channel, inputs: Int(format.channelCount), sampleRate: format.sampleRate)
        self.converter = converter
    }

    public var isDraining: Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .draining = state { return true }
        return false
    }

    public var completionResult: CaptureStopResult? {
        lock.lock()
        defer { lock.unlock() }
        if case .finished(let result) = state { return result }
        return nil
    }

    public func append(_ input: AVAudioPCMBuffer, at when: AVAudioTime? = nil, to buffer: LiveAudioBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if case .finished = state { return }
        guard input.format.sampleRate == monoInputFormat.sampleRate,
              input.format.channelCount == inputChannelCount,
              input.format.commonFormat == .pcmFormatFloat32 else {
            finishLocked(into: buffer, result: .incomplete(.deviceConfigurationChanged))
            return
        }
        let start = when.flatMap { $0.isHostTimeValid ? AVAudioTime.seconds(forHostTime: $0.hostTime) : nil }
        let end = start.map { $0 + Double(input.frameLength) / input.format.sampleRate }
        let frames: AVAudioFrameCount
        let closes: Bool
        switch state {
        case .finished: return
        case .active:
            frames = input.frameLength
            closes = false
            state = .active(lastEnd: end)
        case .draining(let cutoff, let lastEnd):
            // An untimed callback or gap cannot prove that the final frames
            // arrived. Preserve prior audio and report incomplete capture.
            guard let start, let end else {
                finishLocked(into: buffer, result: .incomplete(.missingAudioTimestamp)); return
            }
            if start > cutoff || lastEnd.map({ start - $0 > 1.5 / input.format.sampleRate }) == true {
                finishLocked(into: buffer, result: .incomplete(.audioGap)); return
            }
            frames = AVAudioFrameCount(max(0, min(Double(input.frameLength),
                ((cutoff - start) * input.format.sampleRate).rounded())))
            closes = end + 0.5 / input.format.sampleRate >= cutoff
            state = .draining(cutoff: cutoff, lastEnd: end)
        }
        defer { if closes { finishLocked(into: buffer) } }
        guard frames > 0 else { return }
        guard let channels = input.floatChannelData else {
            buffer.fail("The microphone's samples could not be read.")
            return
        }
        // AVAudioConverter's implicit four-channel-to-mono map can output zeros, so one input is chosen here.
        let count = Int(inputChannelCount), interleaved = input.format.isInterleaved
        append(choice.take((0..<count).map { input in
            let source = channels[interleaved ? 0 : input]
            return (0..<Int(frames)).map { source[interleaved ? $0 * count + input : $0] }
        }), to: buffer)
    }

    private func append(_ samples: [Float], to buffer: LiveAudioBuffer) {
        guard !samples.isEmpty else { return }
        guard let mono = AVAudioPCMBuffer(pcmFormat: monoInputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let destination = mono.floatChannelData?[0] else {
            buffer.fail("The microphone's samples could not be read.")
            return
        }
        mono.frameLength = AVAudioFrameCount(samples.count)
        destination.update(from: samples, count: samples.count)
        convert(mono, into: buffer)
    }

    public func finishThrough(hostTime: UInt64, into buffer: LiveAudioBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard case .active(let lastEnd) = state else { return }
        let cutoff = AVAudioTime.seconds(forHostTime: hostTime)
        // Host ticks and floating point seconds may differ by a fraction of a
        // frame at an exact boundary; use the same nearest-frame rule as append.
        if let lastEnd, lastEnd + 0.5 / monoInputFormat.sampleRate >= cutoff { finishLocked(into: buffer) }
        else { state = .draining(cutoff: cutoff, lastEnd: lastEnd) }
    }

    public func finish(into buffer: LiveAudioBuffer, result: CaptureStopResult = .complete) {
        lock.lock()
        defer { lock.unlock() }
        finishLocked(into: buffer, result: result)
    }

    public func cancel(into buffer: LiveAudioBuffer) {
        lock.lock()
        defer { lock.unlock() }
        buffer.cancel()
        state = .finished(.cancelled)
    }

    private func finishLocked(into buffer: LiveAudioBuffer, result: CaptureStopResult = .complete) {
        if case .finished = state { return }
        append(choice.rest(), to: buffer)
        convert(nil, into: buffer)
        switch buffer.status().state {
        case .cancelled: state = .finished(.cancelled)
        case .failed(let message): state = .finished(.incomplete(.conversionFailed(message)))
        case .recording, .finished: state = .finished(result)
        }
        buffer.finish()
    }

    private func convert(_ input: AVAudioPCMBuffer?, into buffer: LiveAudioBuffer) {
        let capacity = input.map { Int(ceil(Double($0.frameLength) * 16_000 / $0.format.sampleRate)) + 32 } ?? 4_800
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(capacity)) else {
            buffer.fail("The microphone audio buffer could not be created.")
            return
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            guard let input else { outStatus.pointee = .endOfStream; return nil }
            guard !supplied else { outStatus.pointee = .noDataNow; return nil }
            supplied = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error else {
            buffer.fail("Microphone audio conversion failed: \(error?.localizedDescription ?? "unknown format error")")
            return
        }
        if let channel = output.floatChannelData?[0], output.frameLength > 0 {
            buffer.append(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
        }
    }
}
