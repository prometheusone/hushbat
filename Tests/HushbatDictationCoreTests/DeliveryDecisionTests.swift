import Foundation
import Testing
@testable import HushbatDictationCore

@Test func manualClaimPreventsLateAutomaticDelivery() {
    var decision = DeliveryDecision()
    let result1 = decision.claimManual()
    #expect(result1)
    let result2 = decision.beginInsertion()
    #expect(!result2)
    let result3 = decision.claimManual()
    #expect(result3)
    var sending = DeliveryDecision()
    let result4 = sending.beginInsertion()
    #expect(result4)
    let result5 = sending.claimManual()
    #expect(!result5)
    sending.resolve()
    let result6 = sending.beginInsertion()
    #expect(!result6)
}

@Test func finishingCaptureCannotCleanOrInsertBeforeDrain() throws {
    var flow = DictationLifecycle()
    let result7 = flow.beginLoading()
    #expect(result7)
    flow.finishLoading(success: true)
    let started = flow.start()
    let id = try #require(started)
    let result8 = flow.beginRecording(id)
    #expect(result8)
    let result9 = flow.beginFinishingCapture(id)
    #expect(result9)
    let result10 = flow.beginCleanup(id)
    #expect(!result10)
    let result11 = flow.beginInsertion(id)
    #expect(!result11)
    let result12 = flow.beginFinishingCapture(id)
    #expect(!result12)
    flow.cancel()
    let result13 = flow.stopRecording(id)
    #expect(!result13)
    let result14 = flow.finish(id)
    #expect(result14)
}
