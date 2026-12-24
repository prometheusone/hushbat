import Testing
import WhisperKit
@testable import HushbatDictationKit

/// "अमित कल सुबह नेहा को अनुबंध भेजेगा।" in Whisper's tokens.
private let sentence = [
    8485, 227, 48521, 33279, 36158, 31970, 46758, 49316, 8703, 223, 3941, 105, 44500, 8485, 101, 21981,
    44500, 17937, 31970, 33926, 8485, 227, 35082, 8703, 223, 3941, 105, 31945, 3941, 100, 8485, 255, 21981,
    3941, 250, 21981, 3941, 245, 17937, 8703, 97
]

/// Six different sentences about a call, a bill, a meeting, a contract, a train and an order.
private let passage = [
    8485, 103, 27099, 25411, 33279, 48268, 17937, 3499, 48449, 17937, 25411, 27099, 3941, 248, 31970, 33926,
    8485, 99, 33926, 3941, 103, 44500, 25411, 805, 8485, 105, 3941, 250, 21981, 8485, 108, 17937, 44500,
    8703, 223, 46758, 31970, 33926, 8485, 104, 33926, 35082, 31970, 25411, 21981, 3941, 245, 31881, 8703,
    97, 8485, 105, 33279, 46758, 2272, 2803, 8485, 107, 8703, 224, 25411, 33926, 31970, 17937, 37139, 43372,
    8485, 242, 25411, 8485, 229, 45938, 21981, 10353, 8485, 250, 35082, 3941, 113, 25411, 31881, 945, 10076,
    49316, 21981, 8485, 103, 44500, 46758, 21981, 8485, 248, 8703, 223, 41858, 17937, 35082, 17937, 37139,
    43372, 8703, 97, 48449, 31945, 3941, 245, 46758, 3941, 113, 17937, 25411, 31970, 33926, 8485, 99, 33279,
    46758, 27099, 46758, 31881, 31970, 21981, 8485, 99, 3941, 104, 27099, 36158, 25411, 48449, 21981, 31945,
    1649, 8485, 110, 33926, 3941, 245, 33926, 31945, 31970, 21981, 49316, 17937, 3941, 98, 37139, 48521,
    17937, 25411, 31881, 8485, 105, 43372, 3941, 254, 41858, 37139, 43372, 8703, 97, 8485, 227, 48521,
    33279, 36158, 31970, 46758, 49316, 8703, 223, 3941, 105, 44500, 8485, 101, 21981, 44500, 17937, 31970,
    33926, 8485, 227, 35082, 8703, 223, 3941, 105, 31945, 3941, 100, 8485, 255, 21981, 3941, 250, 21981,
    3941, 245, 17937, 8703, 97, 8485, 253, 27099, 25411, 21981, 35082, 1722, 8485, 105, 3941, 250, 21981,
    8485, 103, 27099, 46758, 21981, 3941, 253, 3941, 104, 8703, 231, 25411, 27099, 48521, 2272, 49316,
    21981, 8485, 101, 33279, 41858, 46758, 36158, 31881, 37139, 43372, 8703, 97, 31970, 27099, 48268, 17937,
    8485, 97, 8703, 223, 48521, 8652, 31970, 8703, 223, 25411, 27099, 45938, 33279, 48268, 33926, 31945,
    31970, 17937, 8485, 239, 25411, 27099, 3941, 94, 25411, 8485, 104, 33279, 25411, 49316, 21981, 8485, 99,
    21981, 3941, 244, 49316, 41858, 36158, 21981, 37139, 33926, 30
]

private func readAgain(_ tokens: [Int], _ language: String?) -> Bool {
    DecodingFallback(options: DecodingOptions(compressionRatioThreshold: Repetition.limit(language)),
                     isFirstTokenLogProbTooLow: false, noSpeechProb: 0,
                     compressionRatio: TextUtilities.compressionRatio(of: tokens), avgLogProb: -0.1)?.needsFallback == true
}

@Test func ordinaryHindiIsNotTakenForRepetition() {
    // 2.63: above the limit for every other language.
    #expect(readAgain(passage, "en"))
    #expect(!readAgain(passage, "hi"))
}

@Test func aRepeatedHindiSentenceIsStillReadAgain() {
    #expect(!readAgain(sentence, "hi"))
    for times in 3...5 { #expect(readAgain(Array(repeating: sentence, count: times).flatMap { $0 }, "hi")) }
    #expect(readAgain(Array(repeating: [8485, 105], count: 40).flatMap { $0 }, "hi"))
}

@Test func everyOtherLanguageKeepsTheUsualLimit() {
    #expect(Repetition.limit("hi") == 3)
    for code in [nil, "en", "nl", "ar", "ja", "ur", "mr", "ne"] { #expect(Repetition.limit(code) == 2.4) }
}

@Test func onlyAReadingTheLimitCouldHaveSpoiledIsRepeated() {
    #expect(!Repetition.mayHaveSpoiled([TranscriptionSegment(temperature: 0, compressionRatio: 2.4)]))
    #expect(Repetition.mayHaveSpoiled([TranscriptionSegment(temperature: 0, compressionRatio: 2.5)]))
    #expect(Repetition.mayHaveSpoiled([TranscriptionSegment(temperature: 0.2, compressionRatio: 2)]))
    #expect(Repetition.mayHaveSpoiled([]))
}
