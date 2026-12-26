import ApplicationServices
import Carbon.HIToolbox
import Foundation

// WHY: .project-docs/decisions/2026-12-26-live-mac.md
/// The visual fallback is tied to a single inspection and the display that
/// was actually shown to the model. These are Quartz coordinates, including
/// negative display origins, not AppKit view coordinates or Retina pixels.
struct LiveMacView: Sendable {
    let id: String
    let bounds: CGRect
    let perform: @Sendable (LiveMacPointer) async throws -> Void

    init(bounds: CGRect, id: String = UUID().uuidString,
         perform: @escaping @Sendable (LiveMacPointer) async throws -> Void) {
        self.id = id
        self.bounds = bounds
        self.perform = perform
    }
}

struct LiveMacPointer: Sendable {
    enum Kind: String, Sendable { case click, scroll }

    /// Only advertised during an explicit Use Mac share. Route it through
    /// the same policy, target validation and receipt as other Mac actions.
    static let toolName = "click_screen"
    static var definition: [String: Any] {
        let axis: [String: Any] = ["type": "integer", "minimum": 0, "maximum": 999]
        return ["name": toolName, "strict": true,
                "description": "Click a clear user-requested target on the latest FULL displayed image now, without a prior inspect call. x, y are thousandths from the top-left, 0...999. Only one click per new view. Verify the visible result.",
                "parameters": ["type": "object", "additionalProperties": false, "required": ["x", "y"],
                               "properties": ["x": axis, "y": axis]]]
    }

    static func action(_ call: NativeAgentToolCall) -> NativeAgentToolCall? {
        guard call.name == toolName, Set(call.arguments.keys) == ["x", "y"] else { return nil }
        var arguments = call.arguments
        arguments["action"] = Kind.click.rawValue
        return .init(id: call.id, name: NativeAgentAppControl.toolName,
                     arguments: ["operation": AgentWorkCommand.macAction.name, "arguments": arguments])
    }

    let kind: Kind
    let point: CGPoint
    let delta: Int32

    init(kind: Kind, args: AgentFields, bounds: CGRect) throws {
        try args.check(kind == .scroll ? ["id", "action", "x", "y", "dy"] : ["id", "action", "x", "y"])
        let x = try args.number("x", in: 0...999), y = try args.number("y", in: 0...999)
        guard bounds.width > 0, bounds.height > 0, !bounds.isInfinite else { throw AgentMacAccess.changed }
        self.kind = kind
        point = CGPoint(x: bounds.minX + CGFloat(x) * bounds.width / 1000,
                        y: bounds.minY + CGFloat(y) * bounds.height / 1000)
        let dy = kind == .scroll ? try args.number("dy", in: -900...900) : 0
        guard kind != .scroll || dy != 0 else { throw AgentWorkError.invalid }
        delta = Int32(-dy)
    }

    /// Detect layout shifts under a proposed click, even on a canvas with
    /// no AX controls. Compare the original BGRA pixels in a local area,
    /// not the entire desktop (clocks, videos and notifications can move).
    func matches(shown: LiveScreenFrame, latest: LiveScreenFrame, bounds: CGRect) -> Bool {
        guard shown.source.display == latest.source.display, bounds.contains(point) else { return false }
        let a = shown.source.image, b = latest.source.image
        if a === b { return true }
        guard a.width == b.width, a.height == b.height, a.width > 0, a.height > 0,
              max(a.width, a.height) <= 1920, a.bitsPerPixel == 32, b.bitsPerPixel == 32,
              a.bytesPerRow >= a.width * 4, b.bytesPerRow >= b.width * 4,
              let da = a.dataProvider?.data, let db = b.dataProvider?.data,
              CFDataGetLength(da) / a.bytesPerRow >= a.height, CFDataGetLength(db) / b.bytesPerRow >= b.height,
              let pa = CFDataGetBytePtr(da), let pb = CFDataGetBytePtr(db) else { return false }
        defer { withExtendedLifetime((da, db)) {} }
        let x = Int((point.x - bounds.minX) * CGFloat(a.width) / bounds.width)
        let y = Int((point.y - bounds.minY) * CGFloat(a.height) / bounds.height)
        for row in max(0, y - 20)..<min(a.height, y + 21) {
            let start = max(0, x - 32) * 4, count = min(a.width, x + 33) * 4 - start
            guard count > 0, memcmp(pa + row * a.bytesPerRow + start, pb + row * b.bytesPerRow + start, count) == 0
            else { return false }
        }
        return true
    }

    func events() throws -> [CGEvent] {
        switch kind {
        case .click:
            guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
            else { throw AgentWorkError.unavailable }
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.mouseEventClickState, value: 1)
            }
            return [down, up]
        case .scroll:
            guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)
            else { throw AgentWorkError.unavailable }
            wheel.flags = []
            wheel.location = point
            return [wheel]
        }
    }

    static func post(_ events: [CGEvent], to pid: pid_t) throws {
        guard pid > 0, pid != getpid(), !IsSecureEventInputEnabled(), CGPreflightPostEventAccess() else {
            throw AgentWorkError.issue("post_access", "Check Whytap’s Accessibility permission and the target field.")
        }
        try Task.checkCancellation()
        // Keep a press + release inseparable and scoped to this process.
        for event in events { event.postToPid(pid) }
    }
}
