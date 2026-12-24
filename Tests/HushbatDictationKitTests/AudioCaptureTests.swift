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

/// Independent inputs, as USB interfaces deliver them. `gains` gives each input's amplitude per 50 ms.
private func recordInputs(_ count: Int, channel: AudioInputChannel = .automatic, interleaved: Bool = false,
                          pieces: Int, gains: (Int) -> [Float]) throws -> [Float] {
    let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(count))!
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: interleaved, channelLayout: layout)
    let converter = try LiveAudioConverter(format: format, channel: channel)
    let audio = LiveAudioBuffer()
    // The microphone delivers 100 ms at a time, so a sound can start in the middle of a buffer.
    for block in 0..<(pieces / 2) {
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        pcm.frameLength = 4_800
        for frame in 0..<4_800 {
            let gain = gains(block * 2 + frame / 2_400)
            let wave = Float(sin(Double(block * 4_800 + frame) * 2 * .pi * 440 / 48_000))
            for input in 0..<count {
                pcm.floatChannelData![interleaved ? 0 : input][interleaved ? frame * count + input : frame] = wave * gain[input]
            }
        }
        converter.append(pcm, to: audio)
    }
    converter.finish(into: audio)
    #expect(audio.snapshot().samples.count == pieces * 800, "Time was lost or repeated")
    return audio.snapshot().samples
}

/// The amplitude in each 50 ms, measured away from the edges, where the sample rate conversion smooths a jump.
private func amplitudes(_ samples: [Float]) -> [Float] {
    stride(from: 0, to: samples.count, by: 800).map { start in
        let part = samples[(start + 100)..<min(start + 700, samples.count)]
        return sqrt(part.reduce(0) { $0 + $1 * $1 } / Float(part.count)) * Float(2).squareRoot()
    }
}

private func close(_ value: Float, _ expected: Float) -> Bool { abs(value - expected) <= max(0.000_2, expected * 0.1) }

/// A Focusrite Scarlett Solo has the voice on input 1 and the Mac's own sound on inputs 3 and 4.
@Test(arguments: [false, true])
func automaticKeepsAQuietVoiceWhenAnotherInputIsLouderForAMoment(interleaved: Bool) throws {
    let heard = amplitudes(try recordInputs(4, interleaved: interleaved, pieces: 40) { [0.02, 0, (16..<22).contains($0) ? 0.3 : 0, 0] })
    #expect(heard.allSatisfy { close($0, 0.02) }, "\(heard)")
}

/// The Mac's sound comes first. It either goes on under the voice or has just stopped.
@Test(arguments: [(Float(0.1), Float(0.05)), (0, 0.02)])
func automaticMovesToALowerInputAndKeepsTheStartOfTheVoice(soundUnderVoice: Float, voice: Float) throws {
    let heard = amplitudes(try recordInputs(4, pieces: 40) { $0 < 11 ? [0, 0, 0.3, 0.3] : [voice, 0, soundUnderVoice, soundUnderVoice] })
    #expect(heard.prefix(11).allSatisfy { close($0, 0.3) }, "\(heard)")
    #expect(heard.dropFirst(11).allSatisfy { close($0, voice) }, "\(heard)")
}

/// -62 dBFS is the noise of a preamp with nothing in it. -55 is a noisy one, heard before the voice and in its pauses.
@Test(arguments: [Float(-62), -55])
func automaticDoesNotTakeTheNoiseOfALowerInputForAVoice(noiseLevel: Float) throws {
    let noise = powf(10, noiseLevel / 20) * Float(2).squareRoot()
    let voice = powf(10, -30 / 20) * Float(2).squareRoot()
    let speaking = { (piece: Int) in (7..<15).contains(piece) || piece >= 23 }
    let heard = amplitudes(try recordInputs(4, pieces: 40) { [noise, speaking($0) ? voice : 0, 0, 0] })
    for piece in 7..<40 { #expect(close(heard[piece], speaking(piece) ? voice : 0), "\(piece): \(heard[piece])") }
}

/// A lower input more than 20 dB below the one in use is another voice's echo, not the voice.
@Test func automaticStaysWithAVoiceTwentyDecibelsAboveALowerInput() throws {
    let heard = amplitudes(try recordInputs(4, pieces: 40) { $0 < 10 ? [0, 0.3, 0, 0] : [0.02, 0.3, 0, 0] })
    #expect(heard.allSatisfy { close($0, 0.3) }, "\(heard)")
}

/// Microphones with one or two channels keep following the louder channel, buffer by buffer.
@Test func oneAndTwoChannelMicrophonesFollowTheLouderChannel() throws {
    let one = amplitudes(try recordInputs(1, pieces: 40) { [$0 < 20 ? 0.02 : 0.3] })
    #expect(one.enumerated().allSatisfy { close($1, $0 < 20 ? 0.02 : 0.3) }, "\(one)")
    let two = amplitudes(try recordInputs(2, pieces: 40) { [0.02, (16..<22).contains($0) ? 0.3 : 0] })
    #expect(two.enumerated().allSatisfy { close($1, (16..<22).contains($0) ? 0.3 : 0.02) }, "\(two)")
}

@Test(arguments: [1, 3])
func anInputChosenByHandNeverChanges(number: Int) throws {
    let heard = amplitudes(try recordInputs(4, channel: .number(number), pieces: 40) {
        [$0 < 20 ? 0.02 : 0.3, 0, $0 < 20 ? 0.3 : 0.02, 0]
    })
    let first: Float = number == 1 ? 0.02 : 0.3, second: Float = number == 1 ? 0.3 : 0.02
    #expect(heard.enumerated().allSatisfy { close($1, $0 < 20 ? first : second) }, "\(heard)")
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
