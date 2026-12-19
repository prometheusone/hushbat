import Foundation
import Testing
import HushbatDictationCore

@Test func releaseBeforeMicrophoneStartupCannotStartLate() throws {
    var flow = DictationLifecycle()
    flow.beginLoading()
    flow.finishLoading(success: true)
    let started = flow.start()
    let id = try #require(started)
    let released = flow.stopRecording(id)
    let lateStart = flow.beginRecording(id)
    #expect(released)
    #expect(!lateStart)
    #expect(flow.state == .transcribing(id))
}

@Test func cancellationDuringPreparationMustDrain() throws {
    var flow = DictationLifecycle()
    flow.beginLoading()
    flow.finishLoading(success: true)
    let started = flow.start()
    let id = try #require(started)
    flow.cancel()
    let lateStart = flow.beginRecording(id)
    let next = flow.start()
    #expect(!lateStart)
    #expect(next == nil)
    #expect(flow.state == .cancelling(id))
    flow.finish(id)
    #expect(flow.state == .ready)
}

@Test func releaseKeepsFinalShortAudioChunkAndRejectsLateCallbacks() {
    let buffer = LiveAudioBuffer()
    buffer.append(Array(repeating: 0.25, count: 16_000))
    let older = buffer.snapshot()
    buffer.append([0.5, 0.6, 0.7])
    buffer.finish()
    buffer.append([0.9])
    #expect(older.samples.count == 16_000)
    #expect(buffer.snapshot().samples.count == 16_003)
    #expect(Array(buffer.snapshot().samples.suffix(3)) == [0.5, 0.6, 0.7])
    #expect(buffer.snapshot().state == .finished)
}

@Test func cancellationDiscardsAudioAndCannotBecomeFinished() {
    let buffer = LiveAudioBuffer()
    buffer.append([0.2, 0.3])
    buffer.cancel()
    buffer.append([0.8])
    buffer.finish()
    #expect(buffer.snapshot().samples.isEmpty)
    #expect(buffer.snapshot().state == .cancelled)
}

@Test func microphoneBufferStopsAtExactlyFiveMinutes() {
    let buffer = LiveAudioBuffer()
    buffer.append(Array(repeating: 0, count: LiveAudioBuffer.maximumSamples - 1))
    #expect(buffer.snapshot().state == .recording)
    buffer.append([0.1, 0.2])
    #expect(buffer.snapshot().state == .finished)
    #expect(buffer.snapshot().samples.count == LiveAudioBuffer.maximumSamples)
    #expect(buffer.snapshot().samples.last == 0.1)
}

@Test func partialRevisionAndFinalWordReplaceRatherThanDuplicate() {
    var transcript = StreamingTranscript()
    transcript.update([.init(start: 0, end: 2, text: "Save the")], audioEnd: 2, final: false)
    transcript.update([.init(start: 0, end: 3, text: "Save the project.")], audioEnd: 3, final: false)
    #expect(transcript.confirmedEnd == 0)
    transcript.update([.init(start: 0, end: 3.2, text: "Save the project tomorrow.")], audioEnd: 3.2, final: true)
    #expect(transcript.text == "Save the project tomorrow.")
    transcript.update([.init(start: 0, end: 2, text: "stale")], audioEnd: 4, final: false)
    #expect(transcript.text == "Save the project tomorrow.")
}

@Test func stablePrefixKeepsIntentionalRepetitionAndFlushesTail() {
    var transcript = StreamingTranscript()
    let first = StreamingTranscript.Segment(start: 0, end: 2, text: "Hello again.")
    transcript.update([first], audioEnd: 2.8, final: false)
    transcript.update([first, .init(start: 2, end: 4, text: "Hello")], audioEnd: 4, final: false)
    #expect(transcript.confirmedEnd == 2)
    transcript.update([.init(start: 2, end: 4.2, text: "Hello again tomorrow.")], audioEnd: 4.2, final: true)
    #expect(transcript.text == "Hello again. Hello again tomorrow.")
}

@Test func recentOrUnstableSegmentsStayRevisable() {
    var transcript = StreamingTranscript()
    let first = StreamingTranscript.Segment(start: 0, end: 2, text: "One.")
    transcript.update([first], audioEnd: 2, final: false)
    transcript.update([first], audioEnd: 2.79, final: false)
    #expect(transcript.confirmedEnd == 0)
    transcript.update([first], audioEnd: 2.81, final: false)
    #expect(transcript.confirmedEnd == 2)
    transcript.finish()
    #expect(transcript.text == "One.")
}

@Test func trailingSilenceReusesAudioButNewQuietSpeechInvalidatesIt() {
    let buffer = LiveAudioBuffer()
    // -54 dBFS speech remains above the existing -60 dBFS gate.
    buffer.append(Array(repeating: 0.002, count: 1_600))
    buffer.append(Array(repeating: 0, count: 4_799))
    #expect(buffer.snapshot().recognitionSampleCount == 6_399)
    buffer.append([0])
    #expect(buffer.snapshot().recognitionSampleCount == 6_400)
    buffer.append(Array(repeating: 0, count: 16_000))
    #expect(buffer.snapshot().recognitionSampleCount == 6_400)
    buffer.append(Array(repeating: 0.002, count: 800))
    buffer.finish()
    #expect(buffer.snapshot().recognitionSampleCount == 23_200)
}

@Test func nearSilenceDoesNotInventAudioAndShortFinalSpeechIsKept() {
    let buffer = LiveAudioBuffer()
    buffer.append(Array(repeating: 0.000_01, count: 16_000))
    #expect(buffer.snapshot().recognitionSampleCount == 0)
    buffer.append(Array(repeating: 0.002, count: 800))
    buffer.finish()
    #expect(buffer.snapshot().recognitionSampleCount == 16_800)
}

@Test func quieterFinalWordsRemainEvenBelowTheInitialVoiceGate() {
    let buffer = LiveAudioBuffer()
    buffer.append(Array(repeating: 0.002, count: 1_600))
    buffer.append(Array(repeating: 0.000_2, count: 1_600))
    buffer.append(Array(repeating: 0, count: 16_000))
    buffer.finish()
    #expect(buffer.snapshot().recognitionSampleCount == 8_000)
}

@Test func audioFailureSurvivesFinishAndRejectsFurtherSamples() {
    let buffer = LiveAudioBuffer()
    buffer.append([0.2])
    buffer.fail("Conversion failed")
    buffer.append([0.3])
    buffer.finish()
    #expect(buffer.snapshot().state == .failed("Conversion failed"))
    #expect(buffer.snapshot().samples == [0.2])
    buffer.cancel()
    buffer.fail("Late error")
    #expect(buffer.snapshot().state == .cancelled)
}

@Test func boundedReadsMatchTheSnapshotWithoutHandingOutTheWholeRecording() {
    let buffer = LiveAudioBuffer()
    buffer.append(Array(repeating: 0.25, count: 16_000))
    buffer.append([0.5, 0.6, 0.7])
    let snapshot = buffer.snapshot()
    let status = buffer.status()
    #expect(status.sampleCount == snapshot.samples.count)
    #expect(status.state == snapshot.state)
    #expect(status.level == snapshot.level)
    #expect(status.recognitionSampleCount == snapshot.recognitionSampleCount)
    #expect(status.hasSpeech == snapshot.hasSpeech)
    #expect(buffer.samples(in: 16_000..<16_003) == [0.5, 0.6, 0.7])
    #expect(buffer.samples(in: 0..<status.sampleCount) == snapshot.samples)
    // A range that outruns the audio is clamped rather than trapping.
    #expect(buffer.samples(in: 16_002..<20_000) == [0.7])
    #expect(buffer.samples(in: 30_000..<40_000).isEmpty)
    buffer.cancel()
    // Cancellation clears the audio; a range from an earlier status comes back empty.
    #expect(buffer.samples(in: 0..<status.sampleCount).isEmpty)
    #expect(buffer.status().state == .cancelled)
    #expect(buffer.status().sampleCount == 0)
}

@Test func readyToneAloneIsNotSpeechButSpeechAfterItStillCounts() {
    let tone = Array(repeating: Float(0.2), count: 1_200)   // 75 ms, far above the speech threshold
    let silence = Array(repeating: Float(0), count: 1_600)
    // Without the ignored stretch the same audio is taken for speech.
    let unguarded = LiveAudioBuffer()
    unguarded.append(silence + tone + silence + silence + silence)
    #expect(unguarded.status().hasSpeech)

    // Press, hear the tone, release without a word: nothing to recognize.
    let quiet = LiveAudioBuffer()
    quiet.append(Array(repeating: 0, count: 800))
    quiet.ignoreSpeech(forNext: 4_000)
    quiet.append(Array(repeating: 0, count: 800) + tone)
    #expect(!quiet.status().hasSpeech) // also while the tone is still in an unfinished frame
    quiet.append(silence + silence + silence)
    quiet.finish()
    #expect(!quiet.status().hasSpeech)
    #expect(quiet.status().recognitionSampleCount == 0)
    #expect(quiet.status().sampleCount == 800 + 800 + 1_200 + 4_800) // every sample is still recorded

    // Speaking after the tone counts, and the audio handed to recognition starts at the beginning.
    let spoken = LiveAudioBuffer()
    spoken.ignoreSpeech(forNext: 4_000)
    spoken.append(tone + Array(repeating: 0, count: 2_800))
    #expect(!spoken.status().hasSpeech)
    spoken.append(Array(repeating: Float(0.05), count: 3_200))
    #expect(spoken.status().hasSpeech)
    #expect(spoken.status().recognitionSampleCount == 7_200)
    #expect(spoken.samples(in: 0..<1_200) == tone)

    // Someone who starts talking before the tone and keeps going is not cut off either.
    let early = LiveAudioBuffer()
    early.ignoreSpeech(forNext: 4_000)
    early.append(Array(repeating: Float(0.05), count: 8_000))
    #expect(early.status().hasSpeech)
}

@Test func waveformPeaksCoverOnlyCompleteWindowsAndResumeWhereTheyStopped() {
    let buffer = LiveAudioBuffer()
    var first = [Float](repeating: 0, count: 1_000)
    first[100] = -0.5
    buffer.append(first)
    var second = [Float](repeating: 0, count: 500)
    second[200] = 0.8 // sample 1,200 of the recording, inside the second window
    buffer.append(second)

    let start = buffer.peaks(from: 0, window: 640)
    #expect(start.peaks == [0.5, 0.8])
    #expect(start.end == 1_280)
    // 220 samples are not a window yet.
    #expect(buffer.peaks(from: start.end, window: 640).peaks.isEmpty)
    #expect(buffer.peaks(from: start.end, window: 640).end == 1_280)

    buffer.append([Float](repeating: 0.25, count: 420))
    let next = buffer.peaks(from: start.end, window: 640)
    #expect(next.peaks == [0.25])
    #expect(next.end == 1_920)

    buffer.cancel()
    #expect(buffer.peaks(from: next.end, window: 640).peaks.isEmpty)
    #expect(buffer.peaks(from: next.end, window: 640).end == 0)
}

@Test func waveformHeightIsSilentBelowTheFloorAndFullAtFullScale() {
    #expect(WaveformScale.height(0) == 0)
    #expect(WaveformScale.height(0.003) == 0) // below -48 dBFS
    #expect(WaveformScale.height(1) == 1)
    #expect(WaveformScale.height(0.4) == 1)   // above -10 dBFS
    let quiet = WaveformScale.height(0.02), normal = WaveformScale.height(0.08), loud = WaveformScale.height(0.25)
    #expect(quiet > 0 && quiet < normal && normal < loud && loud < 1)
    // Ordinary speech (about -22 dBFS) sits a little above the middle.
    #expect(normal > 0.5 && normal < 0.75 && quiet < 0.4)
}

@Test func aOneWordDictationIsKeptWhenTheLastLivePassComesBackEmpty() {
    // Seen on 2026-12-05: "Commit" shown while listening, nothing pasted.
    let shown = "Commit"
    #expect(DictationText.choose(live: "", shown: shown, final: .text("Commit"), recognizer: .nemotron)
        == .text("Commit", .parakeetUltra))
    #expect(DictationText.choose(live: "", shown: shown, final: nil, recognizer: .nemotron)
        == .text("Commit", .liveFallback(.nemotron, reason: "The live recognizer's last pass returned no text; the text shown while listening was kept.")))
    #expect(DictationText.choose(live: "", shown: shown, final: .text(""), recognizer: .nemotron)
        == .text("Commit", .liveFallback(.nemotron, reason: "Parakeet Ultra returned no text. The live recognizer's last pass returned no text; the text shown while listening was kept.")))
    #expect(DictationText.choose(live: "", shown: shown, final: .failed(reason: "Busy."), recognizer: .nemotron)
        == .text("Commit", .liveFallback(.nemotron, reason: "Busy. The live recognizer's last pass returned no text; the text shown while listening was kept.")))
    // Nothing heard and nothing shown is still no speech.
    #expect(DictationText.choose(live: "", shown: "", final: .text(""), recognizer: .nemotron) == .noSpeech)
    #expect(DictationText.choose(live: "", shown: "", final: nil, recognizer: .whisper) == .noSpeech)
}

@Test func aNonEmptyLastLivePassKeepsTheEarlierRules() {
    #expect(DictationText.choose(live: "Commit push", shown: "Commit", final: nil, recognizer: .nemotron)
        == .text("Commit push", .live(.nemotron)))
    #expect(DictationText.choose(live: "Comet push", shown: "", final: .text("Commit push"), recognizer: .nemotron)
        == .text("Commit push", .parakeetUltra))
    #expect(DictationText.choose(live: "Comet push", shown: "", final: .text(""), recognizer: .nemotron)
        == .text("Comet push", .liveFallback(.nemotron, reason: "Parakeet Ultra returned no text.")))
}

@Test func whitespaceCannotReplaceSpokenWordsOrTriggerAnEmptyPaste() {
    let choice = DictationText.choose(live: "  ", shown: "Commit", final: .text("\n"), recognizer: .nemotron)
    guard case .text("Commit", .liveFallback(.nemotron, _)) = choice else {
        Issue.record("Lost the last visible words")
        return
    }
    #expect(DictationText.choose(live: "\t", shown: "\u{00a0}", final: .text(" "), recognizer: .whisper) == .noSpeech)
    #expect(DictationText.choose(live: " 你好 ", shown: "", final: nil, recognizer: .whisper) == .text(" 你好 ", .live(.whisper)))
}
