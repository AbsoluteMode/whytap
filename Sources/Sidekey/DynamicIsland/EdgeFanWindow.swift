import Foundation

// WHY: docs/decisions/2026-12-23-edge-commands.md
/// A sliding window over the owner's shortcuts. The plus button is separate.
/// While a meeting is running, keep Stop within reach at every scroll position.
struct EdgeFanWindow: Equatable {
    static let limit = 5
    let selection: [HoverTool]
    private let scrolling: [HoverTool]
    private let stopIndex: Int?
    let offset: Int
    let maxOffset: Int
    let filtering: Bool

    init(selection: [HoverTool], recording: Bool, offset: Int, matches: [HoverTool]? = nil) {
        self.selection = selection
        filtering = matches != nil
        let source = matches ?? selection
        let scrolling = recording ? source.filter { $0 != .meetingRecord } : source
        self.scrolling = scrolling
        stopIndex = recording ? min(source.firstIndex(of: .meetingRecord) ?? source.count, Self.limit - 1) : nil
        let last = max(0, scrolling.count - Self.limit + (recording ? 1 : 0))
        maxOffset = last
        self.offset = min(last, max(0, offset))
    }

    /// Arrow navigation follows the visible order, including a pinned Stop.
    var allTools: [HoverTool] {
        guard let stopIndex else { return scrolling }
        var order = scrolling
        order.insert(.meetingRecord, at: min(stopIndex, order.count))
        return order
    }

    var tools: [HoverTool] { tools(at: offset) }

    func tools(at start: Int) -> [HoverTool] {
        let capacity = Self.limit - (stopIndex == nil ? 0 : 1)
        var visible = Array(scrolling.dropFirst(min(max(0, start), maxOffset)).prefix(capacity))
        if let stopIndex { visible.insert(.meetingRecord, at: min(stopIndex, visible.count)) }
        return visible
    }

    func offsetRevealing(_ tool: HoverTool) -> Int {
        guard let index = scrolling.firstIndex(of: tool) else { return offset }
        let capacity = Self.limit - (stopIndex == nil ? 0 : 1)
        return max(index - capacity + 1, min(index, offset))
    }

    func canMove(_ tool: HoverTool) -> Bool {
        !filtering && selection.contains(tool) && !tool.isComingSoon && (stopIndex == nil || tool != .meetingRecord)
    }
}

/// A mouse wheel has detents. A trackpad delivers many small deltas, including
/// momentum. Accumulate those until a command boundary has been crossed.
struct EdgeFanScroll {
    private var remainder: CGFloat = 0
    private var lastTime: TimeInterval = 0

    mutating func steps(x: CGFloat, y: CGFloat, precise: Bool, mirrored: Bool,
                        began: Bool, timestamp: TimeInterval) -> Int {
        let delta = abs(x) > abs(y) ? (mirrored ? x : -x) : -y
        guard delta.isFinite else { return 0 }
        if began || timestamp - lastTime > 0.22 || delta * remainder < 0 { remainder = 0 }
        lastTime = timestamp
        guard delta != 0 else { return 0 }
        guard precise else {
            remainder = 0
            return delta > 0 ? 1 : -1
        }
        let step: CGFloat = 34
        remainder += min(3 * step, max(-3 * step, delta))
        let count = Int(remainder / step)
        remainder -= CGFloat(count) * step
        return count
    }
}
