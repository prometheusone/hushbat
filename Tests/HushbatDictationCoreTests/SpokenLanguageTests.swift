import Testing
import HushbatDictationCore

@Test func languageNamesAreEnglish() {
    #expect(SpokenLanguage.name("nl") == "Dutch")
    #expect(SpokenLanguage.name("en") == "English")
}
