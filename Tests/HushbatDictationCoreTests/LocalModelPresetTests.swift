import HushbatDictationCore
import Testing

private func setupMac(
    gib: UInt64, silicon: Bool = true, metal: Bool = true,
    pressure: DeviceCapability.Pressure = .normal, thermal: DeviceCapability.Thermal = .nominal
) -> DeviceCapability {
    DeviceCapability(chip: "Test Mac", memoryBytes: gib << 30, appleSilicon: silicon,
                     metalAvailable: metal, pressure: pressure, thermal: thermal, lowPower: false)
}

@Test func setupDoesNotRecommendAnUnsupportedOrUnvalidatedMac() {
    for mac in [setupMac(gib: 7), setupMac(gib: 32, silicon: false), setupMac(gib: 32, metal: false)] {
        #expect(LocalModelPreset.recommended(for: mac, language: "en") == nil)
    }
}

@Test func setupFavorsSmallerEnglishSpeechOnConstrainedMacs() {
    for mac in [setupMac(gib: 8), setupMac(gib: 15)] {
        #expect(LocalModelPreset.recommended(for: mac, language: "en") == .lightweight)
    }
    for mac in [setupMac(gib: 16), setupMac(gib: 32, thermal: .serious), setupMac(gib: 96, pressure: .warning)] {
        #expect(LocalModelPreset.recommended(for: mac, language: "en") == .balanced)
    }
}

@Test func setupProtectsMultilingualSpeechOnSmallMacs() {
    let mac = setupMac(gib: 8)
    #expect(LocalModelPreset.recommended(for: mac, language: "nl") == .balanced)
    #expect(LocalModelPreset.recommended(for: mac, language: "fr") == .balanced)
    #expect(LocalModelPreset.recommended(for: mac, language: nil) == .balanced)
}

@Test func setupSuggestsCompatibleChoicesForExistingSpeechSettings() {
    for preset in LocalModelPreset.allCases {
        #expect(LocalModelPreset(speech: preset.speech, finalText: preset.finalText) == preset)
    }
    // A previous Parakeet selection is inactive for Whisper.
    #expect(LocalModelPreset(speech: .whisper, finalText: .parakeetUltra) == .balanced)
    #expect(LocalModelPreset.expanded.speech == .nemotron)
    #expect(LocalModelPreset.expanded.finalText == .parakeetUltra)
    #expect(LocalModelPreset.balanced.speech == .whisper)
    #expect(LocalModelPreset.lightweight.finalText == .live)
}
