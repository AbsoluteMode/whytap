import AppKit
import SwiftUI

/// All rectangles are in AppKit screen coordinates. Keep the caption's
/// width constant when scrolling toggles the arrow.
enum SubtitleReturnLayout {
    static let hit: CGFloat = 32
    static let inset: CGFloat = 24
    static let rail: CGFloat = 42

    static func inside(panel: CGRect) -> CGRect {
        CGRect(x: panel.maxX - inset - hit, y: panel.minY + inset, width: hit, height: hit)
    }

    static func outside(panel: CGRect, visible: CGRect, occupied: [CGRect]) -> CGRect? {
        let frame = CGRect(x: panel.maxX + 2, y: panel.minY + inset, width: hit, height: hit)
        guard visible.insetBy(dx: 5, dy: 5).contains(frame),
              !occupied.contains(where: { $0.insetBy(dx: -12, dy: -12).intersects(frame) }) else { return nil }
        return frame
    }
}

private struct SubtitleDownArrow: Shape {
    func path(in box: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: box.midX, y: box.minY))
        path.addLine(to: CGPoint(x: box.midX, y: box.maxY))
        path.move(to: CGPoint(x: box.minX, y: box.maxY - box.width / 2))
        path.addLine(to: CGPoint(x: box.midX, y: box.maxY))
        path.addLine(to: CGPoint(x: box.maxX, y: box.maxY - box.width / 2))
        return path
    }
}

struct SubtitleReturnArrow: View {
    let scroll: SubtitleCaptionScroll
    @ObservedObject var targets: SubtitleOverlayHitTargets
    let inside: Bool
    @State private var hover = false
    @FocusState private var focus: Bool
    @AccessibilityFocusState private var assistiveFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let down = targets.pressed == .latest
        let focused = focus || assistiveFocus
        let outline = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let face = inside ? Color.white.opacity(down ? 0.32 : hover ? 0.16 : focused ? 0.12 : 0)
                          : Color.black.opacity(down ? 0.76 : hover ? 0.44 : focused ? 0.32 : 0)
        Button { scroll.follow() } label: {
            ZStack {
                outline.fill(face)
                if !inside && (hover || down) {
                    outline.strokeBorder(.white.opacity(down ? 0.45 : 0.23), lineWidth: 0.9)
                }
                if focused {
                    outline.strokeBorder(.white.opacity(0.97), lineWidth: 1.75)
                        .shadow(color: .black.opacity(0.92), radius: 1.4)
                }
                ZStack {
                    if !inside {
                        SubtitleDownArrow()
                            .stroke(.black.opacity(0.75), style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round))
                            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    }
                    SubtitleDownArrow()
                        .stroke(.white.opacity(inside && !hover && !down && !focused ? 0.86 : 1),
                                style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                }
                .frame(width: 11, height: 13)
                .offset(y: down ? 1 : 0)
            }
            .frame(width: SubtitleReturnLayout.hit, height: SubtitleReturnLayout.hit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .focused($focus)
        .focusEffectDisabled()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: hover)
        .accessibilityLabel("Show latest subtitles")
        .accessibilityFocused($assistiveFocus)
        .background(SubtitleOverlayHitReporter(control: .latest, targets: targets, action: "latest",
                                               activate: { [scroll] in scroll.follow() }))
    }
}

/// A child the size of the button leaves the overlay's resize handles and
/// the rest of the screen untouched. Its first click never takes focus.
final class SubtitleReturnPanel: NSPanel {
    let targets = SubtitleOverlayHitTargets()
    private let scroll: SubtitleCaptionScroll
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(scroll: SubtitleCaptionScroll) {
        self.scroll = scroll
        let side = SubtitleReturnLayout.hit
        super.init(contentRect: CGRect(x: 0, y: 0, width: side, height: side),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .floating
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)
        let host = FirstClickHostingView(rootView: SubtitleReturnArrow(scroll: scroll, targets: targets, inside: false)
            // Fully transparent pixels pass through to the application below.
            .background(Color.black.opacity(TranslationView.marginOpacity)))
        host.sizingOptions = []
        contentView = host
    }

    override func sendEvent(_ event: NSEvent) {
        if targets.handle(event, in: self) { return }
        if event.type == .scrollWheel { scroll.scroll(with: event); return }
        super.sendEvent(event)
    }

    func detach() {
        targets.cancelPress()
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}
