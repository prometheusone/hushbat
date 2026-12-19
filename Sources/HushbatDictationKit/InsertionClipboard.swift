import AppKit
import HushbatDictationCore

/// Values only: pasteboard items and their lazy providers never cross executors.
struct ClipboardContents: Equatable, Sendable {
    let items: [[String: Data]]
}

enum ClipboardWrite: Sendable {
    case changed
    case written(Int)
    case failed(Int)
}

/// The fake exercises the real transaction without touching the user's clipboard.
protocol InsertionClipboardBackend: Sendable {
    @MainActor func changeCount() -> Int
    func read(maxBytes: Int, expecting count: Int) async throws -> ClipboardContents
    @MainActor func replace(with contents: ClipboardContents, expecting count: Int) -> ClipboardWrite
}

struct SystemInsertionClipboard: InsertionClipboardBackend {
    private let pasteboardName: String
    private let afterWrite: @MainActor @Sendable () -> Void

    /// The named-board seam exercises actual AppKit ownership changes without
    /// reading or writing the user's general clipboard.
    init(pasteboardName: String = NSPasteboard.Name.general.rawValue,
         afterWrite: @escaping @MainActor @Sendable () -> Void = {}) {
        self.pasteboardName = pasteboardName
        self.afterWrite = afterWrite
    }

    @MainActor func changeCount() -> Int { NSPasteboard(name: .init(pasteboardName)).changeCount }

    func read(maxBytes: Int, expecting count: Int) async throws -> ClipboardContents {
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/LocalFlowClipboard")
        let arguments = pasteboardName == NSPasteboard.Name.general.rawValue ? [] : ["--pasteboard-name", pasteboardName]
        let data = try await ClipboardSnapshotReader.read(executable: helper, arguments: arguments, maxBytes: maxBytes)
        return try ClipboardSnapshotReader.decode(data, expecting: count, maxBytes: maxBytes)
    }

    @MainActor
    func replace(with contents: ClipboardContents, expecting count: Int) -> ClipboardWrite {
        let board = NSPasteboard(name: .init(pasteboardName))
        // Construct every representation before clearing the current clipboard.
        var items: [NSPasteboardItem] = []
        for representations in contents.items {
            let item = NSPasteboardItem()
            for (type, data) in representations {
                guard item.setData(data, forType: .init(type)) else { return .failed(count) }
            }
            items.append(item)
        }
        guard board.changeCount == count else { return .changed }
        let cleared = board.clearContents()
        guard items.isEmpty || board.writeObjects(items) else { return .failed(cleared) }
        afterWrite()
        // writeObjects fills the generation obtained from clearContents; it
        // does not grant ownership of a later generation from another writer.
        guard board.changeCount == cleared else { return .changed }
        return .written(cleared)
    }
}

public enum ClipboardRecoveryOutcome: Equatable, Sendable {
    case restored, nothingToRestore, clipboardChanged, failed
}

/// Owns clipboard preparation, replacement and restoration as one transaction.
/// Provider reads run in a bounded, read-only helper process. Clipboard mutation
/// stays on the main actor; no AppKit pasteboard instance crosses executors.
actor InsertionClipboard {
    struct Ticket: Equatable, Sendable { let id: UUID }
    private struct Snapshot: Sendable {
        let ticket: Ticket
        let contents: ClipboardContents
        let changeCount: Int
    }
    private enum State {
        case idle
        case preparing(Ticket)
        case prepared(Snapshot)
        case staging(Snapshot)
        case staged(Snapshot, ownedCount: Int)
        case restoring(Snapshot, ownedCount: Int)
        case recovery(Snapshot, ownedCount: Int)
    }
    private var state: State = .idle
    private let backend: any InsertionClipboardBackend

    init(backend: any InsertionClipboardBackend = SystemInsertionClipboard()) { self.backend = backend }

    var hasPendingRecovery: Bool { if case .recovery = state { true } else { false } }
    // The last count check is synchronous beside event dispatch; it does not
    // materialize content or call lazy data providers.
    @MainActor func matches(_ count: Int) -> Bool { backend.changeCount() == count }

    func prepare() async -> Result<Ticket, InsertionFallbackReason> {
        guard case .idle = state else {
            return .failure(hasPendingRecovery ? .clipboardRecoveryPending : .alreadyAttempted)
        }
        let ticket = Ticket(id: UUID())
        state = .preparing(ticket)
        let originalCount = await backend.changeCount()
        for attempt in 0..<2 {
            do {
                try Task.checkCancellation()
                guard await backend.changeCount() == originalCount else { throw InsertionFallbackReason.clipboardChanged }
                let contents = try await backend.read(maxBytes: 32 * 1_024 * 1_024, expecting: originalCount)
                try Task.checkCancellation()
                guard await backend.changeCount() == originalCount else { throw InsertionFallbackReason.clipboardChanged }
                state = .prepared(.init(ticket: ticket, contents: contents, changeCount: originalCount))
                return .success(ticket)
            } catch {
                let reason = error as? InsertionFallbackReason ?? .clipboardUnreadable
                if reason == .clipboardUnreadable, attempt == 0, !Task.isCancelled,
                   await backend.changeCount() == originalCount {
                    // A single transient provider retry; never adopt a newer clipboard.
                    do { try await Task.sleep(for: .milliseconds(60)) }
                    catch { state = .idle; return .failure(.clipboardUnreadable) }
                    continue
                }
                state = .idle
                return .failure(await backend.changeCount() == originalCount ? reason : .clipboardChanged)
            }
        }
        state = .idle
        return .failure(.clipboardUnreadable)
    }

    func abandon(_ ticket: Ticket) {
        if case .prepared(let snapshot) = state, snapshot.ticket == ticket { state = .idle }
    }

    func stage(_ text: String, ticket: Ticket) async -> Result<Int, InsertionFallbackReason> {
        guard case .prepared(let snapshot) = state, snapshot.ticket == ticket else { return .failure(.alreadyAttempted) }
        let content = ClipboardContents(items: [[NSPasteboard.PasteboardType.string.rawValue: Data(text.utf8)]])
        state = .staging(snapshot)
        switch await backend.replace(with: content, expecting: snapshot.changeCount) {
        case .changed:
            state = .idle
            return .failure(.clipboardChanged)
        case .written(let count):
            state = .staged(snapshot, ownedCount: count)
            return .success(count)
        case .failed(let count):
            // A failed write may have partially changed the board. Preserve
            // the snapshot even if a later count can no longer be owned safely.
            state = .recovery(snapshot, ownedCount: count)
            return .failure(await retryRestoration() == .restored ? .clipboardWriteFailed : .clipboardRestoreFailed)
        }
    }

    func restore(_ ticket: Ticket) async -> ClipboardRecoveryOutcome {
        guard case .staged(let snapshot, let count) = state, snapshot.ticket == ticket else { return .nothingToRestore }
        state = .restoring(snapshot, ownedCount: count)
        switch await backend.replace(with: snapshot.contents, expecting: count) {
        case .written:
            state = .idle
            return .restored
        case .changed:
            // A deliberate new clipboard supersedes this successful transaction.
            state = .idle
            return .clipboardChanged
        case .failed(let ownedCount):
            state = .recovery(snapshot, ownedCount: ownedCount)
            return .failed
        }
    }

    func retryRestoration() async -> ClipboardRecoveryOutcome {
        guard case .recovery(let snapshot, let count) = state else { return .nothingToRestore }
        state = .restoring(snapshot, ownedCount: count)
        switch await backend.replace(with: snapshot.contents, expecting: count) {
        case .written:
            state = .idle
            return .restored
        case .changed:
            // Keep recovery available. Only an explicit discard can drop it.
            state = .recovery(snapshot, ownedCount: count)
            return .clipboardChanged
        case .failed(let count):
            state = .recovery(snapshot, ownedCount: count)
            return .failed
        }
    }

    func dismissRecovery() { if case .recovery = state { state = .idle } }
}
