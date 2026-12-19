import Foundation
import HushbatDictationCore

enum ClipboardSnapshotReader {
    private struct Reply: Decodable {
        let version: Int
        let changeCount: Int?
        let items: [[String: Data]]?
        let error: String?
    }

    static func decode(_ data: Data, expecting count: Int, maxBytes: Int) throws -> ClipboardContents {
        guard data.count <= maxBytes * 4 / 3 + 1_048_576,
              let reply = try? JSONDecoder().decode(Reply.self, from: data), reply.version == 1 else {
            throw InsertionFallbackReason.clipboardUnreadable
        }
        if let error = reply.error {
            switch error {
            case "tooLarge": throw InsertionFallbackReason.clipboardTooLarge
            case "changed": throw InsertionFallbackReason.clipboardChanged
            default: throw InsertionFallbackReason.clipboardUnreadable
            }
        }
        guard reply.changeCount == count else { throw InsertionFallbackReason.clipboardChanged }
        guard let items = reply.items, items.count <= 256 else { throw InsertionFallbackReason.clipboardUnreadable }
        var total = 0
        var representations = 0
        for item in items {
            for (type, value) in item {
                representations += 1
                guard representations <= 512, !type.isEmpty, type.utf8.count <= 1_024,
                      value.count <= maxBytes - total else { throw InsertionFallbackReason.clipboardTooLarge }
                total += value.count
            }
        }
        return ClipboardContents(items: items)
    }

    static func read(executable: URL, arguments: [String] = [], maxBytes: Int,
                     timeout: TimeInterval = 2) async throws -> Data {
        let runner = ClipboardReadProcess(executable: executable, arguments: arguments,
            outputLimit: maxBytes * 4 / 3 + 1_048_576, timeout: timeout)
        let worker = Task.detached { try runner.run() }
        return try await withTaskCancellationHandler {
            let data = try await worker.value
            try Task.checkCancellation()
            return data
        } onCancel: { runner.stop(.cancelled) }
    }
}

/// Foundation Process is confined except for locked stop requests. The worker
/// owns pipe reads/waiting; cancellation and deadlines terminate then drain it.
private final class ClipboardReadProcess: @unchecked Sendable {
    enum Stop { case cancelled, timeout, tooLarge }
    private enum State { case pending, running, stopping(Stop), finished }
    private let lock = NSLock()
    private let process = Process()
    private var state: State = .pending
    private let outputLimit: Int
    private let timeout: TimeInterval

    init(executable: URL, arguments: [String], outputLimit: Int, timeout: TimeInterval) {
        process.executableURL = executable
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        self.outputLimit = outputLimit; self.timeout = timeout
    }

    func run() throws -> Data {
        let pipe = Pipe()
        process.standardOutput = pipe
        defer { try? pipe.fileHandleForReading.close(); try? pipe.fileHandleForWriting.close() }
        try lock.withLock {
            guard case .pending = state else { throw CancellationError() }
            do { try process.run() }
            catch { state = .finished; throw InsertionFallbackReason.clipboardHelperUnavailable }
            state = .running
        }
        // Parent must close its copy or EOF cannot arrive when the helper exits.
        try? pipe.fileHandleForWriting.close()
        let deadline = DispatchWorkItem { [weak self] in self?.stop(.timeout) }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }
        var result = Data()
        do {
            while let data = try pipe.fileHandleForReading.read(upToCount: 65_536), !data.isEmpty {
                guard data.count <= outputLimit - result.count else { stop(.tooLarge); break }
                result.append(data)
            }
        } catch { stop(.cancelled) }
        process.waitUntilExit()
        let stop = lock.withLock { () -> Stop? in
            defer { state = .finished }
            if case .stopping(let reason) = state { return reason }
            return nil
        }
        switch stop {
        case .cancelled: throw CancellationError()
        case .timeout: throw InsertionFallbackReason.clipboardReadTimedOut
        case .tooLarge: throw InsertionFallbackReason.clipboardTooLarge
        case nil: break
        }
        guard process.terminationStatus == 0 else { throw InsertionFallbackReason.clipboardUnreadable }
        return result
    }

    func stop(_ reason: Stop) {
        lock.withLock {
            switch state {
            case .finished, .stopping: return
            case .pending: state = .stopping(reason); return
            case .running: state = .stopping(reason)
            }
            guard process.isRunning else { return }
            process.terminate()
            // A provider can ignore SIGTERM. The helper is read-only; killing
            // only our still-running child cannot strand a clipboard mutation.
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.2) { [self] in
                lock.withLock {
                    guard case .stopping = state, process.isRunning else { return }
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
    }
}
