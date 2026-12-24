import Foundation
import AppKit
import Testing
import HushbatDictationCore
@testable import HushbatDictationKit

private final class ClipboardFixture: InsertionClipboardBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 10
    private var contents = ClipboardContents(items: [["public.utf8-plain-text": Data("original clipboard".utf8)]])
    private var reads = 0
    private var writes = 0
    private var readOnMain = false
    private let unreadableReads: Int
    private let changeDuringRead: Bool
    private let failWrites: Set<Int>
    private let readDelay: TimeInterval
    private let cancelFirstRead: Bool
    private let foreignWriteAfterFailure: Bool

    init(unreadableReads: Int = 0, changeDuringRead: Bool = false,
         failWrites: Set<Int> = [], readDelay: TimeInterval = 0,
         cancelFirstRead: Bool = false, foreignWriteAfterFailure: Bool = false) {
        self.unreadableReads = unreadableReads; self.changeDuringRead = changeDuringRead
        self.failWrites = failWrites; self.readDelay = readDelay
        self.cancelFirstRead = cancelFirstRead; self.foreignWriteAfterFailure = foreignWriteAfterFailure
    }
    func changeCount() -> Int { lock.withLock { count } }
    func read(maxBytes: Int, expecting count: Int) async throws -> ClipboardContents { try readBlocking() }
    private func readBlocking() throws -> ClipboardContents {
        if readDelay > 0 { Thread.sleep(forTimeInterval: readDelay) }
        return try lock.withLock {
            reads += 1; readOnMain = readOnMain || Thread.isMainThread
            if cancelFirstRead && reads == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            if changeDuringRead { count += 1 }
            if reads <= unreadableReads { throw InsertionFallbackReason.clipboardUnreadable }
            return contents
        }
    }
    func replace(with value: ClipboardContents, expecting expected: Int) -> ClipboardWrite {
        lock.withLock {
            guard count == expected else { return .changed }
            writes += 1; count += 1
            if failWrites.contains(writes) {
                contents = .init(items: [])
                let owned = count
                if foreignWriteAfterFailure {
                    count += 1
                    contents = .init(items: [["public.utf8-plain-text": Data("foreign clipboard".utf8)]])
                }
                return .failed(owned)
            }
            contents = value
            return .written(count)
        }
    }
    func userCopies(_ text: String) {
        lock.withLock {
            count += 1
            contents = .init(items: [["public.utf8-plain-text": Data(text.utf8)]])
        }
    }
    var observation: (reads: Int, writes: Int, readOnMain: Bool, contents: ClipboardContents) {
        lock.withLock { (reads, writes, readOnMain, contents) }
    }
}

@MainActor private final class DestinationFixture {
    var revision: UInt64 = 10
    var validations = 0
    var posted = 0
    let changeDuringFinalValidation: Bool
    let board: ClipboardFixture?
    init(changeDuringFinalValidation: Bool = false, changeClipboardAfterPaste board: ClipboardFixture? = nil) {
        self.changeDuringFinalValidation = changeDuringFinalValidation; self.board = board
    }
    var destination: InsertionDestination {
        let guardRevision = FocusSnapshot.InteractionGuard(revision: revision, currentRevision: { self.revision })
        return InsertionDestination(appName: "Fixture editor", opaque: false,
            claim: { nil }, validate: {
                await MainActor.run {
                    self.validations += 1
                    // The remote read saw the old field, then input arrived before
                    // control returned to the final main-actor dispatch check.
                    if self.validations == 3 && self.changeDuringFinalValidation { self.revision += 1 }
                    return nil
                }
            }, immediateFailure: { guardRevision.isCurrent ? nil : .interactionChanged },
            preparePaste: { { self.posted += 1; self.board?.userCopies("new user clipboard") } },
            acknowledged: { _ in true })
    }
}

@Test @MainActor func readableEditorRejectsInputDuringFinalValidationAndRestoresClipboard() async {
    let board = ClipboardFixture()
    let original = board.observation.contents
    let destination = DestinationFixture(changeDuringFinalValidation: true)
    let result = await TextInsertion.insert("dictation", destination: destination.destination,
                                          clipboard: InsertionClipboard(backend: board))
    #expect(result == .manual(.interactionChanged))
    #expect(destination.posted == 0)
    #expect(board.observation.contents == original)
}

@Test @MainActor func normalizationAfterStagingBlocksDispatchAndRestoresClipboard() async throws {
    let board = ClipboardFixture()
    let original = board.observation.contents
    let selection = NSRange(location: 2, length: 1)
    let snapshot = try EditorTextSnapshot.capture(value: "éAB", selection: selection).get()
    let fixture = DestinationFixture()
    let destination = InsertionDestination(appName: "Fixture editor", opaque: false,
        claim: { nil }, validate: {
            let current = board.observation.writes == 0 ? "éAB" : "e\u{301}AB"
            return snapshot.change(value: current, selection: selection)
        }, immediateFailure: { nil }, preparePaste: { { fixture.posted += 1 } }, acknowledged: { _ in true })
    let result = await TextInsertion.insert("Z", destination: destination, clipboard: InsertionClipboard(backend: board))
    #expect(result == .manual(.textChanged))
    #expect(fixture.posted == 0)
    #expect(board.observation.writes == 2)
    #expect(board.observation.contents == original)
}

@Test @MainActor func aPasswordFieldThatAppearsBeforeThePasteGetsNothing() async {
    // The first two checks see an ordinary field; the last one, with the text staged, does not.
    for secureFrom in 1...3 {
        let board = ClipboardFixture()
        let original = board.observation.contents
        let fixture = DestinationFixture()
        let destination = InsertionDestination(appName: "Fixture editor", opaque: false,
            claim: { nil }, validate: {
                await MainActor.run {
                    fixture.validations += 1
                    return fixture.validations >= secureFrom ? .secureInput : nil
                }
            }, immediateFailure: { nil }, preparePaste: { { fixture.posted += 1 } }, acknowledged: { _ in true })
        let result = await TextInsertion.insert("dictation", destination: destination, clipboard: InsertionClipboard(backend: board))
        #expect(result == .manual(.secureInput))
        #expect(fixture.posted == 0 && fixture.validations == secureFrom)
        #expect(board.observation.contents == original)
    }
}

@Test @MainActor func whatWasCopiedWhileSpeakingIsBackOnTheClipboardAfterThePaste() async {
    let board = ClipboardFixture()
    board.userCopies("copied while transcribing")
    let copied = board.observation.contents
    let destination = DestinationFixture()
    let result = await TextInsertion.insert("dictation", destination: destination.destination,
                                          clipboard: InsertionClipboard(backend: board))
    #expect(result == .inserted("Fixture editor") && destination.posted == 1)
    #expect(board.observation.contents == copied)
}

@Test @MainActor func slowSnapshotBackendDoesNotRunOnTheInputExecutor() async throws {
    let board = ClipboardFixture(readDelay: 0.05)
    let transaction = InsertionClipboard(backend: board)
    let ticket = try await transaction.prepare().get()
    #expect(!board.observation.readOnMain)
    #expect(board.observation.writes == 0)
    await transaction.abandon(ticket)
}

@Test func unreadableClipboardGetsOneSafeRetryWithoutAnyOverwrite() async {
    let board = ClipboardFixture(unreadableReads: 2)
    let original = board.observation.contents
    let transaction = InsertionClipboard(backend: board)
    #expect(await transaction.prepare() == .failure(.clipboardUnreadable))
    #expect(board.observation.reads == 2)
    #expect(board.observation.writes == 0)
    #expect(board.observation.contents == original)
}

@Test func transientClipboardReadCanRecoverOnlyWithoutARevisionChange() async throws {
    let transient = ClipboardFixture(unreadableReads: 1)
    let transaction = InsertionClipboard(backend: transient)
    let ticket = try await transaction.prepare().get()
    #expect(transient.observation.reads == 2)
    await transaction.abandon(ticket)

    let changed = ClipboardFixture(changeDuringRead: true)
    #expect(await InsertionClipboard(backend: changed).prepare() == .failure(.clipboardChanged))
    #expect(changed.observation.reads == 1)
    #expect(changed.observation.writes == 0)
}

@Test @MainActor func failedRestorationRetainsSnapshotAndBlocksTheNextTransaction() async throws {
    let board = ClipboardFixture(failWrites: [2])
    let original = board.observation.contents
    let clipboard = InsertionClipboard(backend: board)
    let destination = DestinationFixture()
    let result = await TextInsertion.insert("dictation", destination: destination.destination, clipboard: clipboard)
    #expect(destination.posted == 1)
    #expect(result == .unverified(.clipboardRestoreFailed))
    #expect(await clipboard.hasPendingRecovery)
    #expect(await clipboard.prepare() == .failure(.clipboardRecoveryPending))
    #expect(await clipboard.retryRestoration() == .restored)
    #expect(board.observation.contents == original)
    #expect(await !clipboard.hasPendingRecovery)
    let ticket = try await clipboard.prepare().get()
    await clipboard.abandon(ticket)
}

@Test @MainActor func recoveryNeverOverwritesForeignClipboardAndExplicitDiscardReleasesIt() async throws {
    let board = ClipboardFixture(failWrites: [2])
    let clipboard = InsertionClipboard(backend: board)
    _ = await TextInsertion.insert("dictation", destination: DestinationFixture().destination, clipboard: clipboard)
    board.userCopies("keep this new clipboard")
    let userValue = board.observation.contents
    #expect(await clipboard.retryRestoration() == .clipboardChanged)
    #expect(await clipboard.hasPendingRecovery)
    #expect(board.observation.contents == userValue)
    await clipboard.dismissRecovery()
    #expect(await !clipboard.hasPendingRecovery)
    #expect(board.observation.contents == userValue)
    let ticket = try await clipboard.prepare().get()
    await clipboard.abandon(ticket)
}

@Test @MainActor func failedTranscriptWriteStillPreservesOriginalClipboard() async {
    let board = ClipboardFixture(failWrites: [1])
    let original = board.observation.contents
    let destination = DestinationFixture()
    let clipboard = InsertionClipboard(backend: board)
    let result = await TextInsertion.insert("dictation", destination: destination.destination, clipboard: clipboard)
    #expect(result == .manual(.clipboardWriteFailed))
    #expect(destination.posted == 0)
    #expect(board.observation.contents == original)
    #expect(await !clipboard.hasPendingRecovery)
}

@Test @MainActor func copyDuringLastSecurityCheckCannotBecomeThePaste() async {
    let board = ClipboardFixture()
    let clipboard = InsertionClipboard(backend: board)
    let fixture = DestinationFixture()
    let destination = InsertionDestination(appName: "Fixture editor", opaque: false,
        claim: { nil }, validate: { nil }, immediateFailure: {
            board.userCopies("new user clipboard")
            return nil
        }, preparePaste: { { fixture.posted += 1 } }, acknowledged: { _ in true })
    let result = await TextInsertion.insert("dictation", destination: destination, clipboard: clipboard)
    #expect(result == .manual(.clipboardChanged))
    #expect(fixture.posted == 0)
    #expect(board.observation.contents == .init(items: [["public.utf8-plain-text": Data("new user clipboard".utf8)]]))
    #expect(board.observation.writes == 1)
    #expect(await !clipboard.hasPendingRecovery)
}

@Test @MainActor func userClipboardChangeAfterPasteIsPreservedWithoutBlockingFutureWork() async {
    let board = ClipboardFixture()
    let clipboard = InsertionClipboard(backend: board)
    let destination = DestinationFixture(changeClipboardAfterPaste: board)
    #expect(await TextInsertion.insert("dictation", destination: destination.destination, clipboard: clipboard)
            == .inserted("Fixture editor"))
    #expect(board.observation.contents == .init(items: [["public.utf8-plain-text": Data("new user clipboard".utf8)]]))
    #expect(await !clipboard.hasPendingRecovery)
    #expect(board.observation.writes == 1)
}

@Test @MainActor func cancellationAfterDispatchStillAllowsTheDestinationToConsumeThePaste() async {
    let board = ClipboardFixture()
    let original = board.observation.contents
    let clock = ContinuousClock()
    let started = clock.now
    let destination = InsertionDestination(appName: "Fixture editor", opaque: false,
        claim: { nil }, validate: { nil }, immediateFailure: { nil },
        preparePaste: { { withUnsafeCurrentTask { $0?.cancel() } } },
        acknowledged: { _ in started.duration(to: clock.now) >= .milliseconds(25) })
    // The child, not the test runner, is cancelled by the simulated posted event.
    let task = Task { await TextInsertion.insert("dictation", destination: destination,
                                                clipboard: InsertionClipboard(backend: board)) }
    #expect(await task.value == .inserted("Fixture editor"))
    #expect(board.observation.contents == original)
}

@Test func cancellationDuringPreparationDoesNotOverwriteOrStrandTheTransaction() async throws {
    let board = ClipboardFixture(cancelFirstRead: true)
    let clipboard = InsertionClipboard(backend: board)
    let child = Task { await clipboard.prepare() }
    #expect(await child.value == .failure(.clipboardUnreadable))
    #expect(board.observation.writes == 0)
    let ticket = try await clipboard.prepare().get()
    await clipboard.abandon(ticket)
}

@Test @MainActor func failedStageWithLostOwnershipKeepsBothUserClipboardAndRecoverySnapshot() async {
    let board = ClipboardFixture(failWrites: [1], foreignWriteAfterFailure: true)
    let clipboard = InsertionClipboard(backend: board)
    let result = await TextInsertion.insert("dictation", destination: DestinationFixture().destination, clipboard: clipboard)
    #expect(result == .manual(.clipboardRestoreFailed))
    #expect(await clipboard.hasPendingRecovery)
    #expect(await clipboard.retryRestoration() == .clipboardChanged)
    #expect(board.observation.contents == .init(items: [["public.utf8-plain-text": Data("foreign clipboard".utf8)]]))
}

@Test @MainActor func systemClipboardNeverAdoptsAnInterveningWritersGeneration() {
    let name = "localflow-authored-test-" + UUID().uuidString
    let board = NSPasteboard(name: .init(name))
    defer { board.releaseGlobally() }
    board.clearContents()
    #expect(board.setString("authored original", forType: .string))
    let originalCount = board.changeCount
    let adapter = SystemInsertionClipboard(pasteboardName: name, afterWrite: {
        let otherWriter = NSPasteboard(name: .init(name))
        otherWriter.clearContents()
        #expect(otherWriter.setString("authored intervening copy", forType: .string))
    })
    let result = adapter.replace(with: .init(items: [["public.utf8-plain-text": Data("authored dictation".utf8)]]),
                                 expecting: originalCount)
    if case .changed = result {} else { Issue.record("The insertion adopted an external writer's generation") }
    #expect(board.string(forType: .string) == "authored intervening copy")
    #expect(board.changeCount > originalCount)
}

/// macOS does not report the choice back, so this checks what is asked of the pasteboard:
/// the dictation stays on this Mac, and what the person had copied is an ordinary copy again.
@Test @MainActor func onlyTheStagedDictationIsKeptFromOtherDevices() async throws {
    let board = ClipboardFixture()
    let clipboard = InsertionClipboard(backend: board)
    let ticket = try await clipboard.prepare().get()
    let owned = try await clipboard.stage("authored dictation", ticket: ticket).get()
    #expect(owned == 11)
    #expect(board.observation.contents.options == .currentHostOnly)
    #expect(await clipboard.restore(ticket) == .restored)
    #expect(board.changeCount() == 12)
    #expect(board.observation.contents == .init(items: [["public.utf8-plain-text": Data("original clipboard".utf8)]]))
    #expect(board.observation.contents.options == [])
}

/// The real pasteboard must accept the marker types, or every paste would fail.
@Test @MainActor func stagedDictationIsMarkedTransientAndTheOriginalComesBackUnmarked() {
    let name = "localflow-authored-test-" + UUID().uuidString
    let board = NSPasteboard(name: .init(name))
    defer { board.releaseGlobally() }
    board.clearContents()
    #expect(board.setString("authored original", forType: .string))
    let adapter = SystemInsertionClipboard(pasteboardName: name)
    let original = ClipboardContents(items: [[NSPasteboard.PasteboardType.string.rawValue: Data("authored original".utf8)]])

    let before = board.changeCount
    guard case .written(let owned) = adapter.replace(with: .staged("authored dictation"), expecting: before) else {
        Issue.record("The pasteboard refused the staged dictation"); return
    }
    #expect(owned == before + 1 && board.changeCount == owned)
    let types = Set((board.pasteboardItems?.first?.types ?? []).map(\.rawValue))
    #expect(board.string(forType: .string) == "authored dictation")
    #expect(types.isSuperset(of: ClipboardContents.transientMarkers))

    guard case .written = adapter.replace(with: original, expecting: owned) else {
        Issue.record("The original clipboard was not restored"); return
    }
    let restored = Set((board.pasteboardItems?.first?.types ?? []).map(\.rawValue))
    #expect(board.string(forType: .string) == "authored original")
    #expect(restored.isDisjoint(with: ClipboardContents.transientMarkers))
}


@Test func pasteKeyFollowsTheLetterAndFallsBackToTheQwertyPosition() {
    let qwerty: [CGKeyCode: String] = [9: "v", 47: "."]
    let dvorak: [CGKeyCode: String] = [9: "k", 47: "v"]
    // "Dvorak - QWERTY ⌘" types Dvorak, and QWERTY while Command is held.
    let dvorakQwertyCommand: [CGKeyCode: String] = [9: "v", 47: "."]
    let noLatinLetters: [CGKeyCode: String] = [9: "м", 47: "ю"]
    #expect(PasteKey.code { qwerty[$0] } == 9)
    #expect(PasteKey.code { dvorak[$0] } == 47)
    #expect(PasteKey.code { dvorakQwertyCommand[$0] } == 9)
    #expect(PasteKey.code { noLatinLetters[$0] } == 9)
    #expect(PasteKey.code { _ in nil } == 9)
}

/// Whatever layout this Mac uses, the chosen key is one a keyboard has.
@Test @MainActor func pasteKeyReadsTheActiveLayoutWithoutFailing() {
    #expect((0...50).contains(Int(PasteKey.current())))
}
