import AVFoundation
import AudioToolbox
import Foundation
import HushbatDictationCore
import HushbatDictationKit
import Testing

@Test func pinnedInputAndChannelNeverFallBackToAHeadset() throws {
    let source = AudioInputSelection(deviceUID: "interface", channel: .number(2))
    let headset = AudioInputDevice(uid: "headset", name: "Headphones",
        channels: [.init(number: 1, name: "Headset")], isSystemDefault: true)
    let pair = [AudioInputChannelInfo(number: 1, name: "Line"), .init(number: 2, name: "Mic")]
    let interface = AudioInputDevice(uid: "interface", name: "USB interface", channels: pair, isSystemDefault: false)
    let mono = AudioInputDevice(uid: "interface", name: "USB interface", channels: [pair[0]], isSystemDefault: false)
    #expect(try source.resolve(in: [interface]) == interface)
    #expect(try source.resolve(in: [headset, interface]) == interface)
    #expect(throws: (any Error).self) { try source.resolve(in: [headset]) }
    #expect(throws: (any Error).self) { try source.resolve(in: [headset, mono]) }
    #expect(throws: (any Error).self) { try AudioInputSelection.systemDefault.resolve(in: [interface]) }
    #expect(try AudioInputSelection.systemDefault.resolve(in: [interface, headset]) == headset)
    #expect(try source.resolve(in: [interface, headset]).channels[1].number == 2)
}

private func captureHost(_ seconds: Double) -> UInt64 { AVAudioTime.hostTime(forSeconds: seconds) }
private func captureTime(_ seconds: Double) -> AVAudioTime { AVAudioTime(hostTime: captureHost(seconds)) }

private func capturePCM(_ format: AVAudioFormat, frames: Int, offset: Int = 0,
                        gains: [Float] = [0.1]) -> AVAudioPCMBuffer {
    let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    pcm.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<Int(format.channelCount) {
        let pointer = pcm.floatChannelData![format.isInterleaved ? 0 : channel]
        for frame in 0..<frames {
            let index = format.isInterleaved ? frame * Int(format.channelCount) + channel : frame
            pointer[index] = Float(sin(Double(frame + offset) * 2 * .pi * 440 / format.sampleRate)) * gains[channel]
        }
    }
    return pcm
}

@Test func tailUsesActorAcceptanceAndPhysicalReleaseIsDiagnosticOnly() {
    let boundary = CaptureStopBoundary(acceptedHostTime: captureHost(10), physicalStopHostTime: captureHost(9))
    #expect(abs(AVAudioTime.seconds(forHostTime: boundary.cutoffHostTime) - 10.15) < 0.000_001)
    #expect(abs(AVAudioTime.seconds(forHostTime: boundary.deadlineHostTime) - 10.6) < 0.000_001)
    #expect(boundary.physicalStopHostTime == captureHost(9))
    let laterPhysicalEvent = CaptureStopBoundary(acceptedHostTime: captureHost(10), physicalStopHostTime: captureHost(9.9))
    #expect(boundary.cutoffHostTime == laterPhysicalEvent.cutoffHostTime)
}

@Test func onlyARealMicrophoneChangeEndsARecording() {
    // Headphones connecting move the system's input; the bound microphone is untouched.
    #expect(ConfigurationNotice(deviceAlive: true, stillBound: true, engineRunning: true, formatKept: true) == .unaffected)
    #expect(ConfigurationNotice(deviceAlive: false, stillBound: true, engineRunning: true, formatKept: true) == .disconnected)
    #expect(ConfigurationNotice(deviceAlive: true, stillBound: false, engineRunning: true, formatKept: true) == .changed)
    #expect(ConfigurationNotice(deviceAlive: true, stillBound: true, engineRunning: false, formatKept: true) == .changed)
    #expect(ConfigurationNotice(deviceAlive: true, stillBound: true, engineRunning: true, formatKept: false) == .changed)
}

@Test(arguments: [24_000.0, 44_100, 48_000, 96_000])
func captureUsesInputHardwareInsteadOfHeadphoneRate(rate: Double) throws {
    var hardware = AudioStreamBasicDescription()
    hardware.mSampleRate = rate
    hardware.mChannelsPerFrame = 4
    let format = try AudioInputDevice.captureFormat(hardware: hardware, channels: 4)
    #expect(format.sampleRate == rate)
    #expect(format.channelCount == 4)
    #expect(format.commonFormat == .pcmFormatFloat32)
    #expect(!format.isInterleaved)
    let converter = try LiveAudioConverter(format: format, channel: .number(2))
    let audio = LiveAudioBuffer()
    converter.append(capturePCM(format, frames: Int(rate / 10), gains: [0.8, 0.1, 0, 0]), to: audio)
    converter.finish(into: audio)
    let samples = audio.snapshot().samples
    #expect(samples.count == 1_600)
    #expect(abs((samples.max() ?? 0) - 0.1) < 0.01)
}

@Test func staleBluetoothInputOrUnstableHardwareIsRejectedBeforeCapture() {
    var hardware = AudioStreamBasicDescription()
    hardware.mSampleRate = 24_000
    hardware.mChannelsPerFrame = 1
    #expect(throws: (any Error).self) { try AudioInputDevice.captureFormat(hardware: hardware, channels: 4) }
    for rate in [Double.nan, .infinity, 0, -1, 400_000] {
        hardware.mSampleRate = rate
        #expect(throws: (any Error).self) { try AudioInputDevice.captureFormat(hardware: hardware, channels: 1) }
    }
}

@Test(arguments: [1, 2, 4])
func pinnedMicrophoneDeliversSmallHardwareBlocksToAutomaticChannel(channels: Int) throws {
    var hardware = AudioStreamBasicDescription()
    hardware.mSampleRate = 48_000
    hardware.mChannelsPerFrame = UInt32(channels)
    let format = try AudioInputDevice.captureFormat(hardware: hardware, channels: channels)
    let converter = try LiveAudioConverter(format: format)
    let audio = LiveAudioBuffer()
    var gains = Array(repeating: Float(0), count: channels)
    gains[channels - 1] = 0.25
    for offset in stride(from: 0, to: 4_800, by: 128) {
        let block = capturePCM(format, frames: min(128, 4_800 - offset), offset: offset, gains: gains)
        converter.append(block, at: captureTime(2 + Double(offset) / 48_000), to: audio)
    }
    converter.finish(into: audio)
    #expect(audio.status().hasSpeech)
    #expect(audio.status().sampleCount == 1_600)
}

@Test func tailCannotExtendPastMaximumCaptureTime() {
    let boundary = CaptureStopBoundary(acceptedHostTime: captureHost(300), maximumCaptureHostTime: captureHost(300))
    #expect(boundary.cutoffHostTime == captureHost(300))
    #expect(abs(AVAudioTime.seconds(forHostTime: boundary.deadlineHostTime) - 300.45) < 0.000_001)
}

@Test(arguments: [44_100.0, 48_000, 96_000])
func tailIncludesFinal150MillisecondsAcrossCallbacks(rate: Double) throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    let block = Int(rate / 10), halfBlock = Int(rate / 20)
    let converter = try LiveAudioConverter(format: format)
    let audio = LiveAudioBuffer()
    converter.append(capturePCM(format, frames: block), at: captureTime(10), to: audio)
    let boundary = CaptureStopBoundary(acceptedHostTime: captureHost(10.1), physicalStopHostTime: captureHost(9.9))
    converter.finishThrough(hostTime: boundary.cutoffHostTime, into: audio)
    converter.append(capturePCM(format, frames: block, offset: block), at: captureTime(10.1), to: audio)
    #expect(converter.isDraining)
    converter.append(capturePCM(format, frames: block, offset: block * 2), at: captureTime(10.2), to: audio)

    let expectedConverter = try LiveAudioConverter(format: format)
    let expected = LiveAudioBuffer()
    expectedConverter.append(capturePCM(format, frames: block), to: expected)
    expectedConverter.append(capturePCM(format, frames: block, offset: block), to: expected)
    expectedConverter.append(capturePCM(format, frames: halfBlock, offset: block * 2), to: expected)
    expectedConverter.finish(into: expected)
    #expect(converter.completionResult == .complete)
    #expect(audio.snapshot().samples == expected.snapshot().samples)
    #expect(audio.snapshot().samples.count == 4_000)
    converter.append(capturePCM(format, frames: block, offset: block * 3), at: captureTime(10.3), to: audio)
    #expect(audio.snapshot().samples == expected.snapshot().samples)
}

@Test func delayedLargeCallbackIncludesOnlyTheRequestedTail() throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let converter = try LiveAudioConverter(format: format)
    let audio = LiveAudioBuffer()
    converter.append(capturePCM(format, frames: 4_800), at: captureTime(10), to: audio)
    converter.finishThrough(hostTime: captureHost(10.25), into: audio)
    converter.append(capturePCM(format, frames: 19_200, offset: 4_800), at: captureTime(10.1), to: audio)
    #expect(converter.completionResult == .complete)
    #expect(audio.snapshot().samples.count == 4_000)
}

@Test func drainDeadlinePreservesAudioAndCannotBecomeComplete() throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let converter = try LiveAudioConverter(format: format)
    let audio = LiveAudioBuffer()
    converter.append(capturePCM(format, frames: 4_800), at: captureTime(10), to: audio)
    converter.finishThrough(hostTime: captureHost(10.25), into: audio)
    converter.finish(into: audio, result: .incomplete(.drainDeadline))
    converter.append(capturePCM(format, frames: 9_600, offset: 4_800), at: captureTime(10.1), to: audio)
    converter.finish(into: audio)
    #expect(converter.completionResult == .incomplete(.drainDeadline))
    #expect(audio.snapshot().state == .finished)
    #expect(audio.snapshot().samples.count == 1_600)
}

@Test(arguments: [false, true])
func unverifiableTailIsReportedIncomplete(untimed: Bool) throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let converter = try LiveAudioConverter(format: format)
    let audio = LiveAudioBuffer()
    converter.append(capturePCM(format, frames: 4_800), at: captureTime(10), to: audio)
    converter.finishThrough(hostTime: captureHost(10.25), into: audio)
    converter.append(capturePCM(format, frames: 4_800), at: untimed ? nil : captureTime(10.3), to: audio)
    #expect(converter.completionResult == .incomplete(untimed ? .missingAudioTimestamp : .audioGap))
    #expect(audio.snapshot().samples.count == 1_600)
}

@Test func cancellationDuringTailDiscardsAudioImmediately() throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let converter = try LiveAudioConverter(format: format)
    let audio = LiveAudioBuffer()
    converter.append(capturePCM(format, frames: 4_800), at: captureTime(10), to: audio)
    converter.finishThrough(hostTime: captureHost(10.25), into: audio)
    converter.cancel(into: audio)
    converter.append(capturePCM(format, frames: 9_600), at: captureTime(10.1), to: audio)
    converter.finish(into: audio)
    #expect(converter.completionResult == .cancelled)
    #expect(audio.snapshot().state == .cancelled)
    #expect(audio.snapshot().samples.isEmpty)
}

@Test(arguments: [false, true])
func explicitChannelIgnoresLouderNeighbour(interleaved: Bool) throws {
    let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4)!
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                              interleaved: interleaved, channelLayout: layout)
    let converter = try LiveAudioConverter(format: format, channel: .number(2))
    let audio = LiveAudioBuffer()
    for block in 0..<10 {
        converter.append(capturePCM(format, frames: 4_800, offset: block * 4_800,
                                    gains: [0.8, 0.1, 0.7, 0.6]), to: audio)
    }
    converter.finish(into: audio)
    let samples = audio.snapshot().samples
    let rms = sqrt(samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count))
    #expect(samples.count == 16_000)
    #expect(abs(rms - 0.1 / sqrt(2)) < 0.001)
}

@Test(arguments: [0, 3])
func unavailableExplicitChannelIsRejected(number: Int) {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
    #expect(throws: (any Error).self) { try LiveAudioConverter(format: format, channel: .number(number)) }
}

@Test func repeatedStopCannotExtendTail() throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let converter = try LiveAudioConverter(format: format)
    let audio = LiveAudioBuffer()
    converter.append(capturePCM(format, frames: 4_800), at: captureTime(10), to: audio)
    converter.finishThrough(hostTime: captureHost(10.25), into: audio)
    converter.finishThrough(hostTime: captureHost(11), into: audio)
    converter.append(capturePCM(format, frames: 14_400, offset: 4_800), at: captureTime(10.1), to: audio)
    #expect(converter.completionResult == .complete)
    #expect(audio.snapshot().samples.count == 4_000)
}

@Test func stoppingUnknownSessionDoesNotAcquireMicrophone() async {
    let capture = AudioCapture()
    let result = await capture.stop(sessionID: UUID())
    #expect(result == .cancelled)
}
