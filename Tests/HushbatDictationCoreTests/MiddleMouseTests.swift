import Testing
import HushbatDictationCore

@Test func middleMouseHoldFinishesImmediatelyOnRelease() {
    var mouse = MiddleMouseGesture()
    let request = mouse.press(at: 10)
    #expect(request == .start)
    mouse.begin(at: 10, doubleClickInterval: 0.5)
    #expect(mouse.mode == .held)
    #expect(mouse.consumesDrag)
    let release = mouse.release(at: 11)
    #expect(release == .finish)
    #expect(mouse.state == .idle)
    #expect(!mouse.consumesDrag)
    let duplicateRelease = mouse.release(at: 11.1)
    #expect(duplicateRelease == .passThrough)
}

@Test func quickMiddleClickWaitsThenFinishesExactlyOnce() {
    var mouse = MiddleMouseGesture()
    mouse.begin(at: 10, doubleClickInterval: 0.5)
    let release = mouse.release(at: 10.1)
    guard case .waitForSecondClick(let deadline, let remaining) = release else {
        Issue.record("A short first click must leave time for the second click")
        return
    }
    #expect(deadline == 10.5)
    #expect(abs(remaining - 0.4) < 0.000_001)
    let early = mouse.expire(deadline: 10.5, at: 10.499)
    #expect(!early)
    #expect(mouse.ownsCapture)
    let due = mouse.expire(deadline: 10.5, at: 10.5)
    let duplicate = mouse.expire(deadline: 10.5, at: 10.6)
    #expect(due)
    #expect(!duplicate)
    #expect(mouse.state == .idle)
}

@Test func delayedDeliveryPreservesThePhysicalDoubleClickWindow() {
    var mouse = MiddleMouseGesture()
    mouse.begin(at: 10, doubleClickInterval: 0.5)
    // The release happened at 10.1 but delivery was delayed until 11.0. Its
    // remaining wait must not be recomputed as deadline minus delivery time.
    let release = mouse.release(at: 10.1)
    guard case .waitForSecondClick(let deadline, let remaining) = release else {
        Issue.record("The short physical click was incorrectly treated as a long hold")
        return
    }
    #expect(abs(remaining - 0.4) < 0.000_001)
    #expect(deadline - 11.0 < 0) // The old scheduling expression expired immediately.
    let second = mouse.press(at: 10.2)
    let up = mouse.release(at: 10.3)
    let staleExpiry = mouse.expire(deadline: deadline, at: 11.4)
    #expect(second == .latch)
    #expect(up == .consume)
    #expect(!staleExpiry)
    #expect(mouse.mode == .handsFree)
}

@Test func secondPressAtDeadlineLatchesEvenIfItsReleaseIsMuchLater() {
    var mouse = MiddleMouseGesture()
    mouse.begin(at: 10, doubleClickInterval: 0.5)
    _ = mouse.release(at: 10.1)
    let second = mouse.press(at: 10.5)
    let secondUp = mouse.release(at: 12)
    #expect(second == .latch)
    #expect(secondUp == .consume)
    #expect(mouse.state == .handsFree)
    let stop = mouse.press(at: 13)
    #expect(stop == .finish)
}

@Test func doubleClickCanLatchWhileMicrophoneStartupIsPending() throws {
    var flow = DictationLifecycle()
    flow.beginLoading()
    flow.finishLoading(success: true)
    let started = flow.start()
    let id = try #require(started)
    var mouse = MiddleMouseGesture()
    mouse.begin(at: 10, doubleClickInterval: 0.5)
    let firstUp = mouse.release(at: 10.1)
    guard case .waitForSecondClick = firstUp else {
        Issue.record("First release ended microphone preparation")
        return
    }
    let second = mouse.press(at: 10.2)
    let secondUp = mouse.release(at: 10.3)
    #expect(second == .latch)
    #expect(secondUp == .consume)
    #expect(flow.state == .preparing(id))
    let recording = flow.beginRecording(id)
    #expect(recording)
    #expect(mouse.mode == .handsFree)
    #expect(flow.state == .recording(id))
}

@Test func doubleMiddleClickLatchesAndNextClickFinishes() {
    var mouse = MiddleMouseGesture()
    mouse.begin(at: 10, doubleClickInterval: 0.5)
    _ = mouse.release(at: 10.1)
    let secondPress = mouse.press(at: 10.2)
    #expect(secondPress == .latch)
    #expect(mouse.mode == .handsFree)
    let secondRelease = mouse.release(at: 10.3)
    #expect(secondRelease == .consume)
    #expect(mouse.state == .handsFree)
    let oldTimer = mouse.expire(deadline: 10.5, at: 10.5)
    #expect(!oldTimer)
    #expect(mouse.ownsCapture)
    let finishPress = mouse.press(at: 30)
    #expect(finishPress == .finish)
    #expect(!mouse.ownsCapture)
    #expect(mouse.consumesDrag)
    let finishRelease = mouse.release(at: 30.1)
    #expect(finishRelease == .consume)
    #expect(mouse.state == .idle)
}

@Test func aLateSecondClickCannotLatchEvenIfTimerIsDelayed() {
    var mouse = MiddleMouseGesture()
    mouse.begin(at: 10, doubleClickInterval: 0.5)
    _ = mouse.release(at: 10.1)
    let late = mouse.press(at: 10.501)
    #expect(late == .finish)
    #expect(mouse.state == .awaitingRelease)
    let timer = mouse.expire(deadline: 10.5, at: 10.6)
    #expect(!timer)
    let release = mouse.release(at: 10.7)
    #expect(release == .consume)
}

@Test func cancellationAndManualFinishClearEveryMouseRecordingMode() {
    for phase in 0..<4 {
        var mouse = MiddleMouseGesture()
        mouse.begin(at: 10, doubleClickInterval: 0.5)
        if phase >= 1 { _ = mouse.release(at: 10.1) }
        if phase >= 2 { _ = mouse.press(at: 10.2) }
        if phase >= 3 { _ = mouse.release(at: 10.3) }
        mouse.endCapture()
        #expect(!mouse.ownsCapture)
        #expect(mouse.mode == .inactive)
        let staleTimer = mouse.expire(deadline: 10.5, at: 10.6)
        #expect(!staleTimer)
        let finalRelease = mouse.release(at: 10.7)
        #expect(finalRelease == (phase == 0 || phase == 2 ? .consume : .passThrough))
        #expect(mouse.state == .idle)
    }
}

@Test func removingTapCancelsHeldPendingAndHandsFreeCapture() {
    for phase in 0..<4 {
        var mouse = MiddleMouseGesture()
        mouse.begin(at: 10, doubleClickInterval: 0.5)
        if phase >= 1 { _ = mouse.release(at: 10.1) }
        if phase >= 2 { _ = mouse.press(at: 10.2) }
        if phase >= 3 { _ = mouse.release(at: 10.3) }
        let owned = mouse.reset()
        let duplicateReset = mouse.reset()
        #expect(owned)
        #expect(!duplicateReset)
        #expect(mouse.state == .idle)
    }
}

@Test func rejectedStartsAndOldTimersCannotAffectANewMouseSession() {
    var mouse = MiddleMouseGesture()
    let request = mouse.press(at: 10)
    #expect(request == .start)
    // The controller rejected capture, so begin is not called and mouse events retain their owner.
    let unownedRelease = mouse.release(at: 10.1)
    #expect(unownedRelease == .passThrough)
    mouse.begin(at: 20, doubleClickInterval: 0.5)
    _ = mouse.release(at: 20.1)
    mouse.endCapture()
    mouse.begin(at: 21, doubleClickInterval: 0.5)
    _ = mouse.release(at: 21.1)
    let previousTimer = mouse.expire(deadline: 20.5, at: 21.5)
    #expect(!previousTimer)
    #expect(mouse.ownsCapture)
    let currentTimer = mouse.expire(deadline: 21.5, at: 21.5)
    #expect(currentTimer)
}
