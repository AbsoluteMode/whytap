import Foundation

/// Transient chat command. It never enters the owner's saved tool order.
enum EdgeLumiPlacement: Equatable {
    case hidden, first, last
}

// WHY: docs/decisions/2026-12-23-edge-commands.md
/// A sliding window over the owner's shortcuts. The plus button is separate.
/// A recording has a separate Stop control. Hide Record in the fan and
/// search, keeping the complete saved order for drag-and-drop persistence.
struct EdgeFanWindow: Equatable {
    static let limit = 5
    let selection: [HoverTool]
    let savedTools: [HoverTool]
    let allTools: [HoverTool]
    let allCommands: [EdgeFanTarget]
    let lumi: EdgeLumiPlacement
    let offset: Int
    let maxOffset: Int
    let filtering: Bool

    static func available(_ tools: [HoverTool], recording: Bool) -> [HoverTool] {
        recording ? tools.filter { $0 != .meetingRecord } : tools
    }

    init(selection: [HoverTool], recording: Bool, offset: Int, matches: [HoverTool]? = nil,
         lumi: EdgeLumiPlacement = .hidden, lumiMatch: Int? = nil) {
        self.selection = selection
        self.lumi = lumi
        filtering = matches != nil
        savedTools = Self.available(selection, recording: recording)
        allTools = matches.map { Self.available($0, recording: recording) } ?? savedTools
        var commands = allTools.map(EdgeFanTarget.tool)
        if lumi != .hidden {
            if !filtering { commands.insert(.lumi, at: lumi == .first ? 0 : commands.count) }
            else if let lumiMatch { commands.insert(.lumi, at: min(commands.count, max(0, lumiMatch))) }
        }
        allCommands = commands
        maxOffset = max(0, commands.count - Self.limit)
        self.offset = min(maxOffset, max(0, offset))
    }

    var tools: [HoverTool] { tools(at: offset) }
    var commands: [EdgeFanTarget] { commands(at: offset) }

    func tools(at start: Int) -> [HoverTool] {
        commands(at: start).compactMap(\.toolValue)
    }

    func commands(at start: Int) -> [EdgeFanTarget] {
        let offset = min(max(0, start), maxOffset)
        return Array(allCommands.dropFirst(offset).prefix(Self.limit))
    }

    func offsetRevealing(_ command: EdgeFanTarget) -> Int {
        guard let index = allCommands.firstIndex(of: command) else { return offset }
        return max(index - Self.limit + 1, min(index, offset))
    }

    func canMove(_ tool: HoverTool) -> Bool {
        !filtering && savedTools.contains(tool) && !tool.isComingSoon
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
