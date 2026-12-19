import Foundation

/// Draft segments may change. Only a consecutive, repeated prefix with audio
/// beyond its end is committed; subsequent decoding starts at that exact boundary.
public struct StreamingTranscript: Sendable {
    public struct Segment: Sendable, Equatable {
        public let start: Float
        public let end: Float
        public let text: String
        public init(start: Float, end: Float, text: String) {
            self.start = start
            self.end = end
            self.text = TextPolicy.normalized(text)
        }
    }
    public enum State: Sendable { case listening, finished }
    public private(set) var state: State = .listening
    public private(set) var confirmedEnd: Float = 0
    private var confirmed: [Segment] = []
    private var draft: [Segment] = []

    public init() {}
    public var text: String {
        TextPolicy.normalized((confirmed + draft).map(\.text).joined(separator: " "))
    }

    public mutating func update(_ segments: [Segment], audioEnd: Float, final: Bool) {
        guard state == .listening else { return }
        var end = confirmedEnd
        let valid = segments.filter { segment in
            guard segment.start.isFinite, segment.end.isFinite,
                  segment.start >= confirmedEnd - 0.02,
                  segment.end > end, segment.end <= audioEnd + 0.02,
                  !segment.text.isEmpty else { return false }
            end = segment.end
            return true
        }
        if final {
            draft = valid
            state = .finished
            return
        }
        var stableCount = 0
        for (old, new) in zip(draft, valid) {
            guard old.text == new.text, abs(old.end - new.end) <= 0.3,
                  new.end <= audioEnd - 0.8 else { break }
            stableCount += 1
        }
        confirmed.append(contentsOf: valid.prefix(stableCount))
        if stableCount > 0 { confirmedEnd = valid[stableCount - 1].end }
        draft = Array(valid.dropFirst(stableCount))
    }

    /// Used only when the final audio snapshot is exactly the one already decoded.
    public mutating func finish() { state = .finished }
}
