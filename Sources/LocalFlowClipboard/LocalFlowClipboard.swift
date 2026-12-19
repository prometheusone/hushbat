import AppKit

/// A one-shot, read-only process. Pasteboard providers execute on this process's
/// main thread, so an unresponsive provider cannot block LocalFlow's input loop.
@main
struct LocalFlowClipboard {
    private struct Reply: Encodable {
        let version = 1
        let changeCount: Int?
        let items: [[String: Data]]?
        let error: String?
    }

    static func main() {
        let reply: Reply = autoreleasepool {
            let board: NSPasteboard
            let arguments = Array(CommandLine.arguments.dropFirst())
            if arguments.isEmpty { board = .general }
            else if arguments.count == 2, arguments[0] == "--pasteboard-name",
                    arguments[1].hasPrefix("localflow-authored-test-") {
                board = NSPasteboard(name: .init(arguments[1]))
            } else { return Reply(changeCount: nil, items: nil, error: "unreadable") }
            let count = board.changeCount
            let limit = 32 * 1_024 * 1_024
            guard let entries = board.pasteboardItems else {
                guard (board.types ?? []).isEmpty else { return Reply(changeCount: nil, items: nil, error: "unreadable") }
                return Reply(changeCount: count, items: [], error: nil)
            }
            guard entries.count <= 256 else { return Reply(changeCount: nil, items: nil, error: "tooLarge") }
            var copied: [[String: Data]] = []
            var total = 0
            var representationCount = 0
            for item in entries {
                var representations: [String: Data] = [:]
                for type in item.types {
                    representationCount += 1
                    guard representationCount <= 512, type.rawValue.utf8.count <= 1_024 else {
                        return Reply(changeCount: nil, items: nil, error: "tooLarge")
                    }
                    guard let data = item.data(forType: type) else {
                        return Reply(changeCount: nil, items: nil, error: "unreadable")
                    }
                    guard data.count <= limit - total else { return Reply(changeCount: nil, items: nil, error: "tooLarge") }
                    total += data.count
                    representations[type.rawValue] = data
                }
                copied.append(representations)
            }
            guard board.changeCount == count else { return Reply(changeCount: nil, items: nil, error: "changed") }
            return Reply(changeCount: count, items: copied, error: nil)
        }
        // Payloads travel only through the anonymous pipe, never files or logs.
        do { try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(reply)) }
        catch { exit(1) }
    }
}
