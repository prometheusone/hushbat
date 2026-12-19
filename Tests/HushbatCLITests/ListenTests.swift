import Testing
@testable import hushbat

@Test func redirectedDiagnosticsDoNotReceivePartialSpeech() {
    var preview = ListenPreview()
    let output = preview.receive("uncommitted phrase", terminalWidth: nil)
    #expect(output == nil)
    #expect(preview.last == "uncommitted phrase")
    let blank = preview.receive("  ", terminalWidth: 80)
    #expect(blank == nil)
    #expect(preview.last == "uncommitted phrase")
}

@Test func terminalPreviewClipsRepeatsAndControlCharacters() {
    var preview = ListenPreview()
    let line = preview.receive("old words", terminalWidth: 9)
    #expect(line == "\r\u{1B}[K… words")
    let repeated = preview.receive("old words", terminalWidth: 9)
    #expect(repeated == nil)
    let control = preview.receive("Hi\n\u{1B}[K", terminalWidth: 80)
    #expect(control == "\r\u{1B}[K… Hi[K")
}

@Test func invalidRecordingLimitsFailBeforeOpeningTheMicrophone() throws {
    #expect(try Options(["--seconds", "0.5"]).seconds == 0.5)
    for value in ["inf", "nan", "0", "-1", "1e999"] {
        #expect(throws: Failure.self) { try Options(["--seconds", value]) }
    }
}
