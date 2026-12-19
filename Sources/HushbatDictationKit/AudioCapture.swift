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
    private let channel: AudioInputChannel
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
        self.channel = channel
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
        guard let channels = input.floatChannelData,
              let mono = AVAudioPCMBuffer(pcmFormat: monoInputFormat, frameCapacity: frames),
              let destination = mono.floatChannelData?[0] else {
            buffer.fail("The microphone's samples could not be read.")
            return
        }
        // USB interfaces expose independent/discrete inputs, not speaker positions.
        // AVAudioConverter's implicit four-channel-to-mono map can output zeros.
        // Automatic preserves the existing strongest-input behavior. Explicit
        // channel selection never changes when another input becomes louder.
        let stride = input.format.isInterleaved ? Int(input.format.channelCount) : 1
        var selected = 0
        var greatestEnergy = -Double.infinity
        let candidates: Range<Int>
        switch channel {
        case .automatic: candidates = 0..<Int(input.format.channelCount)
        case .number(let number): candidates = (number - 1)..<number
        }
        for channel in candidates {
            let source = channels[input.format.isInterleaved ? 0 : channel]
            let offset = input.format.isInterleaved ? channel : 0
            var energy = 0.0
            for frame in 0..<Int(frames) {
                let sample = source[frame * stride + offset]
                energy += Double(sample * sample)
            }
            if energy > greatestEnergy { greatestEnergy = energy; selected = channel }
        }
        let source = channels[input.format.isInterleaved ? 0 : selected]
        let offset = input.format.isInterleaved ? selected : 0
        mono.frameLength = frames
        for frame in 0..<Int(frames) { destination[frame] = source[frame * stride + offset] }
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
