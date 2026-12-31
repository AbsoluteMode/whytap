import SwiftUI

/// Both transparent margins belong to the command host. Search them in
/// screen coordinates so a preview follows the row as companions move.
struct EdgePreviewContext {
    let compact: CGRect
    let area: CGRect

    static func offset(opensRight: Bool, compactWidth: CGFloat) -> CGFloat {
        opensRight ? compactWidth + 8 : -(HistoryHoverPreviewPolicy.bubbleWidth + 8)
    }

    func frame(rowTop: CGFloat, height: CGFloat, opensRight: Bool, avoiding obstacles: [CGRect]) -> CGRect? {
        let range = EdgeCommandLayout.previewRange(compact: compact, in: area)
        let width = HistoryHoverPreviewPolicy.bubbleWidth
        var best: CGRect?
        // Prefer a full preview on the usual side. If neither side fits,
        // use the tallest clear span and retain the existing overflow fade.
        for right in [opensRight, !opensRight] {
            let x = compact.minX + Self.offset(opensRight: right, compactWidth: compact.width)
            guard x >= area.minX, x + width <= area.maxX else { continue }
            // Include the 6 pt slide on entry. The drawer is 8 pt away.
            let blocked = obstacles.filter { !$0.isEmpty && $0.maxX > x - 6 && $0.minX < x + width + 6 }
                .sorted { $0.maxY > $1.maxY }
            var start = range.lowerBound
            var candidate: CGRect?
            var distance = CGFloat.infinity
            func consider(until end: CGFloat) {
                let visible = min(height, end - start)
                guard visible > 0 else { return }
                let top = EdgePreviewPlacement.top(row: rowTop, height: visible, in: start...end)
                if let current = candidate, current.height > visible
                    || (current.height == visible && distance <= abs(top - rowTop)) { return }
                distance = abs(top - rowTop)
                candidate = CGRect(x: x, y: compact.maxY - top - visible, width: width, height: visible)
            }
            for obstacle in blocked {
                consider(until: min(range.upperBound, compact.maxY - obstacle.maxY - 8))
                start = max(start, compact.maxY - obstacle.minY + 8)
                if start >= range.upperBound { break }
            }
            consider(until: range.upperBound)
            if let candidate, candidate.height > (best?.height ?? 0) { best = candidate }
            if best?.height == height { break }
        }
        return best
    }
}

struct EdgePreviewPlacement: ViewModifier {
    let rowTop: CGFloat
    let opensRight: Bool
    let compactWidth: CGFloat
    let context: () -> EdgePreviewContext?
    @State private var height: CGFloat = 0
    @State private var obstacles = EdgePopupCoordinator.shared.previewObstacles

    nonisolated static func top(row: CGFloat, height: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        max(range.lowerBound, min(row, range.upperBound - height))
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if let context = context() {
            let frame = context.frame(rowTop: rowTop, height: height, opensRight: opensRight, avoiding: obstacles)
            let visible = frame?.height ?? 0
            content
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .frame(height: visible, alignment: .top)
                .mask {
                    if height > visible {
                        LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    } else {
                        Color.black
                    }
                }
                .offset(x: (frame?.minX ?? context.compact.minX) - context.compact.minX,
                        y: context.compact.maxY - (frame?.maxY ?? context.compact.maxY))
                // Never animate the preview through another window.
                .animation(nil, value: frame)
                .onReceive(EdgePopupCoordinator.shared.$previewObstacles) { if obstacles != $0 { obstacles = $0 } }
        } else {
            content.offset(x: EdgePreviewContext.offset(opensRight: opensRight, compactWidth: compactWidth),
                           y: rowTop)
        }
    }
}

extension HoverTool {
    func edgeSymbol(mode: TranscriptionMode) -> String {
        switch self {
        case .dropMode: IslandDropModeControl.systemImage(for: mode)
        case .outputLang: "character.textbox"
        default: HoverToolRegistry.info(for: self).sfSymbol
        }
    }

    func edgeTitle(mode: TranscriptionMode) -> String {
        switch self {
        case .dropMode: "Drop · " + IslandDropModeControl.label(for: mode)
        case .screenshot: "Screenshot"
        default: HoverToolRegistry.info(for: self).title
        }
    }
}

extension IslandHoverPanelMode {
    /// Used for the active ring and for editors that have no navigation of their own.
    var edgeTool: HoverTool? {
        switch self {
        case .controls, .edgeShortcuts: nil
        case .history: .clipboard
        case .tasks: .tasks
        case .calendar: .calendar
        case .notifications: .notifs
        case .monitor: .monitor
        case .languagePicker: .inputLang
        case .outputLanguagePicker: .outputLang
        case .vocabularyEditor: .vocab
        case .fillerEditor: .filler
        case .switchWords: .layoutSwitch
        case .caseVault: .caseVault
        case .brightness: .brightness
        }
    }

    var edgeTitle: String? {
        switch self {
        case .languagePicker: "Input language"
        case .outputLanguagePicker: "Output language"
        case .history: nil  // History puts Back alongside the tabs.
        case .vocabularyEditor: "Vocabulary"
        case .fillerEditor: "Filler words"
        case .switchWords: "Layout switch"
        case .controls, .edgeShortcuts, .monitor, .notifications, .brightness, .caseVault, .calendar, .tasks: nil
        }
    }

    /// The content defines the size. In particular, changing the number of
    /// launcher shortcuts must never change how many notifications fit.
    @MainActor
    func edgeHeight(base: CGFloat, measured: EdgeContentHeight?) -> CGFloat {
        let fit = measured?.mode == self ? measured?.height : nil
        let header = edgeTitle == nil ? 0 : EdgeCommandHeader.height
        let height: CGFloat
        switch self {
        case .controls:
            return 0
        case .edgeShortcuts:
            height = EdgeShortcutPicker.height
        case .history:
            let minimum = HistoryHoverView.edgeHeight(count: 0, selected: false, canPaste: false)
            let maximum = HistoryHoverView.edgeHeight(count: HistoryHoverView.visibleRowCount, selected: true, canPaste: true)
            height = min(maximum, max(minimum, fit ?? minimum))
        case .notifications:
            height = min(340, max(136, fit ?? 196))
        case .monitor:
            height = min(352, max(156, fit ?? 320))
        case .vocabularyEditor, .fillerEditor:
            height = min(230, max(84, fit ?? 114))
        case .switchWords:
            height = min(248, max(80, fit ?? 112))
        case .brightness:
            height = fit ?? IslandBrightnessStrip.contentHeight
        case .caseVault:
            if let fit {
                height = min(IslandCaseVaultStyle.panelHeight + EdgeCommandHeader.height, max(154, fit))
            } else {
                height = base
            }
        case .tasks:
            height = min(base, max(106, fit ?? base))
        case .languagePicker, .outputLanguagePicker:
            height = EdgeLanguagePicker.height
        case .calendar:
            height = min(base, fit ?? base)
        }
        return header + height
    }
}

/// Report intrinsic heights from inside the scrolling region. Measuring the
/// viewport itself would feed the previous panel size back into the next one.
struct EdgeContentHeight: PreferenceKey, Equatable {
    let mode: IslandHoverPanelMode
    let height: CGFloat
    static let defaultValue: Self? = nil

    static func reduce(value: inout Self?, nextValue: () -> Self?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    func edgeContentHeight(_ mode: IslandHoverPanelMode, adding insets: CGFloat = 0) -> some View {
        modifier(EdgeHeightReader(mode: mode, insets: insets))
    }
}

private struct EdgeHeightReader: ViewModifier {
    @Environment(\.islandEdgeStyle) private var edge
    let mode: IslandHoverPanelMode
    let insets: CGFloat

    func body(content: Content) -> some View {
        content.background {
            if edge {
                GeometryReader { proxy in
                    Color.clear.preference(key: EdgeContentHeight.self,
                        value: .init(mode: mode, height: ceil(proxy.size.height + insets)))
                }
                .allowsHitTesting(false)
            }
        }
    }
}

struct EdgeTermChip: View {
    let term: String
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            Text(term)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(term)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .modifier(EdgeButton(radius: 6))
            .accessibilityLabel("Remove \(term)")
            .help("Remove \(term)")
        }
        .foregroundStyle(.white)
        .padding(.leading, 9)
        .padding(.trailing, 2)
        .frame(maxWidth: 140)
        .frame(height: 24)
        .background(.white.opacity(0.095), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct EdgeCommandHeader: View {
    static let height: CGFloat = 34
    let title: String
    let tool: HoverTool
    let back: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            IslandHoverBackButton(destination: tool.rawValue, action: back)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .frame(height: Self.height)
    }
}

/// A short motion along the inward normal connects each result to the ring.
/// Native text fields keep their scale. The slider unfolds along its track.
struct EdgeCommandMotion: Equatable {
    let travel: CGFloat
    let scaleX: CGFloat
    let scaleY: CGFloat
    let duration: Double

    // Ease in over the first few frames, then decelerate without overshooting the
    // ring. The native sample renderer uses the same curve as the live view.
    static let curve = UnitCurve.bezier(startControlPoint: .init(x: 0.21, y: 0.30),
                                        endControlPoint: .init(x: 0.23, y: 1))
    var animation: Animation { .timingCurve(Self.curve, duration: duration) }

    static let editor = EdgeCommandMotion(9, 1, 1, 0.24)

    init(_ mode: IslandHoverPanelMode) {
        switch mode {
        case .controls:          self.init(12, 0.98, 0.98, 0.26)
        case .edgeShortcuts:     self.init(9, 1, 0.99, 0.25)
        case .history:           self.init(10, 1, 0.99, 0.23)
        case .tasks:             self = .editor
        case .calendar:          self.init(12, 0.99, 0.99, 0.27)
        case .notifications:     self.init(13, 1, 0.99, 0.25)
        case .monitor:           self.init(10, 0.99, 0.99, 0.25)
        case .languagePicker,
             .outputLanguagePicker: self.init(8, 1, 1, 0.22)
        case .vocabularyEditor,
             .fillerEditor:      self.init(6, 1, 1, 0.21)
        case .switchWords:       self.init(7, 1, 1, 0.21)
        case .caseVault:         self = .editor
        case .brightness:        self.init(4, 0.94, 1, 0.20)
        }
    }

    private init(_ travel: CGFloat, _ scaleX: CGFloat, _ scaleY: CGFloat, _ duration: Double) {
        self.travel = travel
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.duration = duration
    }

    func offset(from side: IslandPosition) -> CGSize {
        side.surfaceOffset(travel)
    }

    func transition(from side: IslandPosition, reduced: Bool) -> AnyTransition {
        guard !reduced else { return .identity }
        let start = EdgeCommandPhase(motion: self, side: side, progress: 0)
        let end = EdgeCommandPhase(motion: self, side: side, progress: 1)
        return .asymmetric(
            insertion: .modifier(active: start, identity: end).animation(animation),
            removal: .opacity.animation(.easeOut(duration: 0.09))
        )
    }
}

/// AppKit has already positioned the panel and its pointer regions at
/// their destination. Animate the complete glass surface once, independently
/// of changes to its intrinsic height, keyboard focus or search results.
struct EdgeCommandEntrance: ViewModifier {
    let mode: IslandHoverPanelMode
    let side: IslandPosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered: IslandHoverPanelMode?

    @ViewBuilder func body(content: Content) -> some View {
        let motion = EdgeCommandMotion(mode)
        // While switching in place, keep the desktop covered. Fading
        // from zero again produces a bright flash on a light wallpaper.
        let start: CGFloat = entered == nil ? 0 : 0.76
        content
            .modifier(EdgeCommandPhase(motion: motion, side: side,
                progress: reduceMotion || entered == mode ? 1 : start))
            .animation(reduceMotion ? nil : motion.animation, value: entered)
            .onChange(of: mode, initial: true) { _, next in entered = next }
    }
}

struct EdgeCommandPhase: ViewModifier, Animatable {
    let motion: EdgeCommandMotion
    let side: IslandPosition
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let delta = motion.offset(from: side)
        let remaining = 1 - progress
        let anchor = side.surfaceAnchor
        return content
            .scaleEffect(x: 1 - (1 - motion.scaleX) * remaining,
                         y: 1 - (1 - motion.scaleY) * remaining, anchor: anchor)
            .offset(x: delta.width * remaining, y: delta.height * remaining)
            .opacity(progress)
    }
}
