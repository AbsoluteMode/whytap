import SwiftUI

/// The lifetime of the user's choice is independent of the tool and its outcome.
/// Use monotonic time so clock corrections cannot skip the readable hold.
struct ApprovalFeedback {
    let id = UUID()
    let allow: Bool
    var inline = false
    var voice = false
    private let start = SuspendingClock.now
    // Only the two animated intervals need a running timeline. Anchor
    // the exit to the actual end of the hold, even after a main-thread stall.
    enum Phase: Equatable { case drawing, holding, leaving(SuspendingClock.Instant) }
    var phase: Phase = .drawing
    var holding: Bool { phase == .holding }
    var showingCard: Bool { phase == .drawing }
    static let drawn = 0.88
    static let fade = drawn + 3.25
    static let duration = fade + 0.40

    /// Only the decision travels to the wing. Each owner cancels its own
    /// animation when superseded, independently of request processing.
    @MainActor
    func animate(_ advance: @escaping @MainActor (ApprovalFeedback?) -> Void) -> Task<Void, Never> {
        Task {
            var feedback = self
            do {
                try await Task.sleep(for: .seconds(Self.drawn), tolerance: .milliseconds(8), clock: .suspending)
                feedback.phase = .holding
                advance(feedback)
                try await Task.sleep(for: .seconds(Self.fade - Self.drawn), tolerance: .milliseconds(8), clock: .suspending)
                feedback.phase = .leaving(.now)
                advance(feedback)
                try await Task.sleep(for: .seconds(Self.duration - Self.fade), tolerance: .milliseconds(8), clock: .suspending)
                advance(nil)
            } catch { return }
        }
    }

    func frame() -> Frame {
        func seconds(since instant: SuspendingClock.Instant) -> Double {
            let time = instant.duration(to: .now).components
            return Double(time.seconds) + Double(time.attoseconds) / 1e18
        }
        let elapsed: Double
        switch phase {
        case .drawing: elapsed = min(seconds(since: start), Self.drawn)
        case .holding: elapsed = Self.drawn
        case .leaving(let exit): elapsed = Self.fade + seconds(since: exit)
        }
        return Frame(allow: allow, elapsed: elapsed, inline: inline, voice: voice)
    }

    struct Frame {
        let allow: Bool
        let elapsed: Double
        var inline = false
        var voice = false

        private func ease(_ from: Double, _ to: Double) -> Double {
            let t = min(1, max(0, (elapsed - from) / (to - from)))
            return t * t * (3 - 2 * t)
        }

        var card: Double { inline ? 1 - ease(0.18, 0.36) : 1 - ease(0.06, 0.40) }
        var controls: Double { inline ? 1 : 1 - ease(0, 0.18) }

        func opacity(reduceMotion: Bool) -> Double {
            inline ? 0 : ease(0.19, reduceMotion ? 0.50 : 0.47) * (1 - ease(fade, duration))
        }

        func stroke(_ index: Int, reduceMotion: Bool) -> Double {
            if reduceMotion { return 1 }
            if allow { return ease(0.32, drawn) }
            return index == 0 ? ease(0.32, 0.63) : ease(0.57, drawn)
        }
    }
}

/// Case and Agent share one result glyph. The caller owns the slot and
/// lifetime, and supplies the event so VoiceOver can distinguish the two.
struct ActionResultMark: View {
    enum Event {
        case decision(ApprovalFeedback.Frame)
        case completed
    }

    private let frame: ApprovalFeedback.Frame
    private let label: LocalizedStringKey
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ event: Event) {
        switch event {
        case .decision(let frame):
            self.frame = frame
            label = frame.allow ? "You allowed this action" : "You declined this action"
        case .completed:
            frame = .init(allow: true, elapsed: ApprovalFeedback.drawn)
            label = "Action completed"
        }
    }

    var body: some View {
        Canvas { context, size in
            let side = size.height * (size.height < 30 ? 0.665 : 0.61)
            context.translateBy(x: (size.width - side) / 2, y: (size.height - side) / 2)
            context.scaleBy(x: side / 100, y: side / 100)
            let ink = frame.allow
                ? Color(.sRGB, red: 96/255, green: 188/255, blue: 98/255)
                : Color(.sRGB, red: 226/255, green: 91/255, blue: 81/255)
            if !frame.allow {
                let ring = Path(ellipseIn: CGRect(x: 7, y: 7, width: 86, height: 86))
                context.stroke(ring, with: .color(ink), lineWidth: 6.8)
            }
            drawSymbol(in: &context, ink: ink)
        }
        .opacity(frame.opacity(reduceMotion: reduceMotion))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private func drawSymbol(in context: inout GraphicsContext, ink: Color) {
        func draw(_ index: Int, _ points: [CGPoint]) {
            let progress = frame.stroke(index, reduceMotion: reduceMotion)
            guard progress > 0 else { return }
            var path = Path()
            path.addLines(points)
            context.stroke(path.trimmedPath(from: 0, to: progress), with: .color(ink),
                           style: StrokeStyle(lineWidth: 9.5, lineCap: .round, lineJoin: .round))
        }
        if frame.allow {
            draw(0, [.init(x: 26.5, y: 51), .init(x: 43.5, y: 68), .init(x: 74, y: 32)])
        } else {
            draw(0, [.init(x: 33.5, y: 33.5), .init(x: 66.5, y: 66.5)])
            draw(1, [.init(x: 66.5, y: 33.5), .init(x: 33.5, y: 66.5)])
        }
    }
}
