import Foundation
import Testing
import HushbatDictationCore
@testable import HushbatDictationKit

@Test func clipboardHelperReplyValidatesRevisionSchemaAndRetainedSize() throws {
    let good = Data(#"{"version":1,"changeCount":17,"items":[{"public.utf8-plain-text":"aGVsbG8="}]}"#.utf8)
    #expect(try ClipboardSnapshotReader.decode(good, expecting: 17, maxBytes: 10)
            == ClipboardContents(items: [["public.utf8-plain-text": Data("hello".utf8)]]))
    #expect(throws: InsertionFallbackReason.clipboardChanged) {
        try ClipboardSnapshotReader.decode(good, expecting: 18, maxBytes: 10)
    }
    #expect(throws: InsertionFallbackReason.clipboardTooLarge) {
        try ClipboardSnapshotReader.decode(good, expecting: 17, maxBytes: 4)
    }
    for invalid in ["garbage", #"{"version":99,"changeCount":17,"items":[]}"#,
                    #"{"version":1,"changeCount":17,"items":[{"public.utf8-plain-text":"!invalid-base64!"}]}"#] {
        #expect(throws: InsertionFallbackReason.clipboardUnreadable) {
            try ClipboardSnapshotReader.decode(Data(invalid.utf8), expecting: 17, maxBytes: 10)
        }
    }
}

@Test func clipboardHelperTimeoutTerminatesAndDrainsOnlyItsChild() async {
    let started = ContinuousClock.now
    do {
        _ = try await ClipboardSnapshotReader.read(executable: URL(filePath: "/bin/sleep"),
                                                   arguments: ["5"], maxBytes: 16, timeout: 0.05)
        Issue.record("The stalled helper unexpectedly succeeded")
    } catch { #expect(error as? InsertionFallbackReason == .clipboardReadTimedOut) }
    #expect(started.duration(to: .now) < .seconds(2))
}

@Test func clipboardHelperOutputLimitStopsUnboundedOutput() async {
    do {
        _ = try await ClipboardSnapshotReader.read(executable: URL(filePath: "/usr/bin/yes"),
                                                   arguments: ["authored fixture"], maxBytes: 16, timeout: 2)
        Issue.record("Unbounded helper output unexpectedly succeeded")
    } catch { #expect(error as? InsertionFallbackReason == .clipboardTooLarge) }
}

@Test func missingClipboardHelperFailsWithoutStartingOtherWork() async {
    do {
        _ = try await ClipboardSnapshotReader.read(executable: URL(filePath: "/localflow-missing-fixture-helper"),
                                                   maxBytes: 16)
        Issue.record("Missing helper unexpectedly succeeded")
    } catch { #expect(error as? InsertionFallbackReason == .clipboardHelperUnavailable) }
}

@Test func cancelledClipboardHelperIsDrainedBeforeReturning() async {
    let task = Task {
        try await ClipboardSnapshotReader.read(executable: URL(filePath: "/bin/sleep"),
                                               arguments: ["5"], maxBytes: 16, timeout: 10)
    }
    task.cancel()
    do { _ = try await task.value; Issue.record("Cancelled clipboard helper unexpectedly succeeded") }
    catch { #expect(error is CancellationError) }
}
