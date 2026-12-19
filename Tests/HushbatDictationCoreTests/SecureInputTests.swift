import Testing
import HushbatDictationCore

@Test func secureInputHeldByAnotherAppDoesNotBlockTheAppInFront() {
    let chrome = SecureInput.heldByApp(processID: 1408, name: "Google Chrome")
    #expect(!chrome.blocks(destination: 1392))
    #expect(chrome.refusal(destination: 1392) == nil)
    #expect(!chrome.blocks(destination: 0))
}

@Test func secureInputBlocksTheAppHoldingIt() {
    let chrome = SecureInput.heldByApp(processID: 1408, name: "Google Chrome")
    #expect(chrome.blocks(destination: 1408))
    #expect(chrome.refusal(destination: 1408)?.title == "Secure input is on in Google Chrome")
}

@Test func secureInputHeldByAnUnnamedOrBackgroundProcessBlocksEveryDestination() {
    for held in [SecureInput.heldElsewhere(name: nil), .heldElsewhere(name: "SecurityAgent")] {
        #expect(held.blocks(destination: 1392))
        #expect(held.blocks(destination: 0))
        #expect(held.refusal(destination: 1392) != nil)
    }
    #expect(!SecureInput.off.blocks(destination: 1392))
}
