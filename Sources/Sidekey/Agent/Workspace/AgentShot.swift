import AppKit
import WhytapCaseKit

struct AgentShot {
    struct State: Equatable {
        var crop: CGRect
        var marks: [Mark] = []
    }

    struct Mark: Equatable {
        let id: String
        let kind: String
        let regions: [CGRect]
        let points: [CGPoint]
        let text: String
        var color: String
        var width: Int
        var bounds: CGRect {
            if !regions.isEmpty { return regions.reduce(.null) { $0.union($1) } }
            return points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        }
    }

    static let editGuide = """
    edits is an array of actions, e.g. [{"op":"rectangle","lines":[2,3],"color":"red"}].
    Use {op:rectangle|ellipse|highlight|underline|redact|crop, lines:[line numbers] OR quote:"words" OR rect:[x,y,w,h]}.
    quote may also take lines to disambiguate. Optional padding in points 0..120. Redact is opaque black.
    {op:arrow|pen,points:[[x,y],...]}, {op:text|counter,at:[x,y],text:"..."}. Coordinates 0..1000, top-left of original.
    color red|yellow|green|blue|orange|purple|black|white, width 1..12. Add mark:"m1" to replace a mark in place.
    {op:style,mark,color?,width?}, {op:remove,mark}, {op:uncrop}, {op:reset}, or {op:undo} / {op:redo} alone.
    """

    let id = "shot-" + String(UUID().uuidString.prefix(12))
    let source: AgentShotSource
    private(set) var history: AgentVersions<State>
    private(set) var rendered: CGImage
    var lines: [AgentShotLine]?
    private var nextMark = 1
    var revision: Int { history.revision }
    var state: State { history.value }
    var cost: Int { source.cost + (rendered === source.image ? 0 : rendered.bytesPerRow * rendered.height) }

    init(source: AgentShotSource) {
        self.source = source
        self.history = AgentVersions(State(crop: source.bounds))
        self.rendered = source.image
    }

    var metadata: AgentFields {
        let marks = state.marks.map { mark -> AppControlValue in
            .object(["mark": .string(mark.id), "op": .string(mark.kind), "rect": source.box(mark.bounds),
                     "color": .string(mark.color), "width": .int(mark.width)])
        }
        return ["id": .string(id), "revision": .int(revision), "width": .int(source.image.width),
                "height": .int(source.image.height), "display_id": .int(Int(source.display)),
                "crop": source.box(state.crop), "marks": .array(marks),
                "canUndo": .bool(history.canUndo), "canRedo": .bool(history.canRedo),
                "editGuide": .string(Self.editGuide)]
    }

    func visibleLines(_ state: State) -> [AgentShotLine] {
        let covers = state.marks.filter { $0.kind == "redact" }.flatMap(\.regions)
        return (lines ?? []).filter { line in
            state.crop.contains(line.rect) && !covers.contains(where: { $0.intersects(line.rect) })
        }
    }

    mutating func recognize(using recognizeFrame: (AgentShotSource) async throws -> [AgentShotLine] = AgentShotLine.recognize) async throws {
        guard lines == nil else { return }
        // Vision may fail to initialize a request under memory pressure. Retry
        // recognition once on the exact retained pixels, never the live display.
        for attempt in 0...1 {
            do {
                try Task.checkCancellation()
                let output = try await recognizeFrame(source)
                try Task.checkCancellation()
                lines = output
                return
            } catch is CancellationError { throw AgentWorkError.cancelled }
            catch {
                guard !Task.isCancelled else { throw AgentWorkError.cancelled }
                if attempt == 1 {
                    throw AgentWorkError.issue("ocr_failed", "Shot could not recognize text. Use a visual preview of this same Shot if the model accepts images.")
                }
                try await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    func transcript(_ offset: Int) throws -> AgentFields {
        let items = visibleLines(state)
        guard offset <= items.count else { throw AgentWorkError.invalid }
        var lines: [AppControlValue] = []
        var size = 0
        for item in items.dropFirst(offset) {
            if size >= 14_000 || lines.count >= 80 { break }
            size += item.text.utf8.count
            lines.append(.object(["line": .int(item.id), "text": .string(item.text), "rect": source.box(item.rect)]))
        }
        let next = offset + lines.count
        return ["lines": .array(lines), "nextOffset": next < items.count ? .int(next) : .null]
    }

    /// Changes are rendered against the frozen original before a single
    /// commit. A failed second edit never leaves the first half applied.
    func editing(_ edits: [AgentFields]) async throws -> Self {
        guard (1...24).contains(edits.count) else { throw AgentWorkError.invalid }
        var next = self
        if edits.count == 1, let edit = edits.first, let op = edit["op"]?.string, ["undo", "redo"].contains(op) {
            try edit.check(["op"])
            try next.history.step(back: op == "undo")
        } else {
            if edits.contains(where: { $0["lines"] != nil || $0["quote"] != nil }) {
                try await next.recognize()
            }
            var proposed = state
            for edit in edits {
                try Task.checkCancellation()
                try next.apply(edit, to: &proposed)
                guard proposed.marks.count <= 64 else {
                    throw AgentWorkError.issue("too_many_marks", "Remove an existing mark first.")
                }
            }
            guard proposed != state else { throw AgentWorkError.issue("unchanged", "The screenshot already has this state.") }
            next.history.replace(proposed)
        }
        next.rendered = try await AgentShotRenderer.render(source: source, state: next.state)
        try Task.checkCancellation()
        return next
    }

    private mutating func apply(_ edit: AgentFields, to state: inout State) throws {
        let op = try edit.string("op")
        let colors = ["red", "yellow", "green", "blue", "orange", "purple", "black", "white"]
        let target: Int?
        if edit["mark"] != nil {
            let id = try edit.string("mark")
            guard let index = state.marks.firstIndex(where: { $0.id == id }) else {
                throw AgentWorkError.issue("unknown_mark", "Read the current marks and choose one of their IDs.")
            }
            target = index
        } else { target = nil }
        let old = target.map { state.marks[$0] }
        let id = old?.id ?? "m\(nextMark)"
        let style: Set<String> = ["op", "mark", "color", "width"]
        let location: Set<String> = ["lines", "quote", "rect", "padding"]
        let color = try edit.choice("color", colors, default: old?.color ?? (op == "highlight" ? "yellow" : "red"))
        let width = try edit.number("width", in: 1...12, default: old?.width ?? 3)
        var points: [CGPoint] = []
        var regions: [CGRect] = []
        var text = ""
        switch op {
        case "reset", "uncrop":
            try edit.check(["op"])
            state.crop = source.bounds
            if op == "reset" { state.marks.removeAll() }
            return
        case "style":
            try edit.check(style)
            guard let target, old?.kind != "redact", edit["color"] != nil || edit["width"] != nil else { throw AgentWorkError.invalid }
            state.marks[target].color = color
            state.marks[target].width = width
            return
        case "remove":
            try edit.check(["op", "mark"])
            guard let target else { throw AgentWorkError.invalid }
            state.marks.remove(at: target)
            return
        case "crop", "rectangle", "ellipse", "highlight", "underline", "redact":
            let fields: Set<String> = op == "crop" ? ["op"] : op == "redact" ? ["op", "mark"] : style
            try edit.check(location.union(fields))
            regions = try self.regions(edit, state: state)
            let padding = try edit.number("padding", in: 0...120, default: edit["rect"] == nil ? (op == "crop" ? 16 : 3) : 0)
            if ["rectangle", "ellipse", "crop"].contains(op) {
                regions = [regions.reduce(.null) { $0.union($1) }]
            }
            regions = regions.map { $0.insetBy(dx: -CGFloat(padding), dy: -CGFloat(padding)).intersection(source.bounds) }
            if op == "crop" {
                guard let crop = regions.first, crop.width >= 1, crop.height >= 1 else { throw AgentWorkError.invalid }
                state.crop = crop
                return
            }
        case "arrow", "pen":
            try edit.check(style.union(["points"]))
            guard let values = edit["points"]?.array, (2...256).contains(values.count),
                  op != "arrow" || values.count == 2 else { throw AgentWorkError.invalid }
            points = try values.map { try source.point($0) }
            guard points.contains(where: { $0 != points[0] }) else { throw AgentWorkError.invalid }
        case "counter", "text":
            try edit.check(style.union(["at", "text"]))
            points = [try source.point(edit["at"])]
            text = try edit.string("text", max: op == "counter" ? 3 : 2048)
        default: throw AgentWorkError.invalid
        }
        let mark = Mark(id: id, kind: op, regions: regions, points: points, text: text,
                        color: op == "redact" ? "black" : color, width: width)
        guard mark.bounds.insetBy(dx: -0.01, dy: -0.01).intersects(state.crop) else {
            throw AgentWorkError.issue("outside_crop", "The mark is outside the visible crop.")
        }
        if let target { state.marks[target] = mark }
        else {
            nextMark += 1
            state.marks.append(mark)
        }
    }

    private func regions(_ edit: AgentFields, state: State) throws -> [CGRect] {
        if let rect = edit["rect"] {
            guard edit["quote"] == nil, edit["lines"] == nil else { throw AgentWorkError.invalid }
            return [try source.region(rect)]
        }
        var candidates = visibleLines(state)
        if edit["lines"] != nil {
            guard let items = edit["lines"]?.array, (1...64).contains(items.count) else { throw AgentWorkError.invalid }
            let ids = Set(items.compactMap(\.int))
            guard ids.count == items.count else { throw AgentWorkError.invalid }
            candidates = candidates.filter { ids.contains($0.id) }
            guard candidates.count == ids.count else { throw AgentWorkError.issue("missing_line", "Read the visible lines again.") }
        }
        if edit["quote"] != nil {
            return try AgentShotLine.match(edit.string("quote", max: 1200), in: candidates)
        }
        guard edit["lines"] != nil, !candidates.isEmpty else { throw AgentWorkError.invalid }
        return candidates.map(\.rect)
    }
}
