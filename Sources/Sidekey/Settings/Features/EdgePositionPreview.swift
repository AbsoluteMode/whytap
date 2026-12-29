import SwiftUI

/// Both grips move one panel. Commit only on release so leaving Settings or
/// cancelling a gesture cannot write an intermediate location.
struct EdgePositionPreview: View {
    @ObservedObject var preferences: EdgeFanPreferences
    @ObservedObject var store: HoverLayoutStore
    let mode: TranscriptionMode
    @State private var dragStart: EdgePanelPosition?
    @State private var draft: EdgePanelPosition?
    @State private var cancelled = false
    @State private var hovering = false
    @GestureState private var dragging = false
    @FocusState private var focused: Bool

    private var position: EdgePanelPosition { draft ?? EdgePanelPosition(preferences.edge) }
    private var columns: Int {
        switch store.edgeTools.count {
        case 0...1: return 1
        case 2...6: return 2
        case 7...9: return 3
        case 10...12: return 4
        case 13...16: return 5
        default: return 6
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { proxy in
                let count = max(1, store.edgeTools.count)
                let rows = (count + columns - 1) / columns
                let size = CGSize(width: 38 + columns * 22, height: max(51, 18 + rows * 22))
                let travel = CGSize(width: max(0, proxy.size.width - size.width - 20),
                                    height: max(0, proxy.size.height - size.height - 26))
                ZStack(alignment: .topLeading) {
                    desktop
                    panel
                        .frame(width: size.width, height: size.height)
                        .contentShape(Rectangle())
                        .focusable()
                        .focused($focused).focusEffectDisabled()
                        .onHover { hovering = $0 }
                        .onKeyPress(phases: [.down, .repeat]) { key in
                            if key.key == .escape, dragging {
                                draft = nil
                                cancelled = true
                                return .handled
                            }
                            guard !dragging, key.modifiers.subtracting([.shift, .numericPad]).isEmpty else { return .ignored }
                            let step: CGFloat = key.modifiers.contains(.shift) ? 0.10 : 0.02
                            switch key.key {
                            case .leftArrow: nudge(-step, 0)
                            case .rightArrow: nudge(step, 0)
                            case .upArrow: nudge(0, step)
                            case .downArrow: nudge(0, -step)
                            default: return .ignored
                            }
                            return .handled
                        }
                        .gesture(gesture(travel: travel))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Move Edge tools")
                        .accessibilityValue("\(Int((position.x * 100).rounded()))% from left, \(Int(((1 - position.y) * 100).rounded()))% from top")
                        .accessibilityHint("Use the arrow keys. Hold Shift for larger steps. Escape cancels a drag.")
                        .accessibilityAction(named: "Move left") { nudge(-0.02, 0) }
                        .accessibilityAction(named: "Move right") { nudge(0.02, 0) }
                        .accessibilityAction(named: "Move up") { nudge(0, 0.02) }
                        .accessibilityAction(named: "Move down") { nudge(0, -0.02) }
                        .offset(x: 10 + position.x * travel.width, y: 16 + (1 - position.y) * travel.height)
                }
                .coordinateSpace(name: "edge-desktop")
            }
            .frame(width: 356, height: 182)
            Text("Drag the panel by either side to move it.")
                .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
        }
        .frame(maxWidth: .infinity)
        .onChange(of: dragging) { _, now in
            if !now { clearDrag() }
        }
        .onChange(of: preferences.edge) { _, _ in
            if dragging { cancelled = true; draft = nil }
        }
    }

    private func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        preferences.set(position.offset(dx: dx, dy: dy).anchor)
    }

    private func clearDrag() {
        draft = nil
        dragStart = nil
        cancelled = false
    }

    private func gesture(travel: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("edge-desktop"))
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                if dragStart == nil { dragStart = position; focused = true }
                guard !cancelled else { return }
                draft = dragStart?.moved(by: CGSize(width: value.translation.width, height: -value.translation.height),
                                         travel: travel)
            }
            .onEnded { value in
                defer { clearDrag() }
                guard !cancelled, let dragStart, hypot(value.translation.width, value.translation.height) >= 2 else { return }
                preferences.set(dragStart.moved(by: CGSize(width: value.translation.width, height: -value.translation.height),
                                                 travel: travel).anchor)
            }
    }

    private var panel: some View {
        let active = hovering || dragging || focused
        return HStack(spacing: 5) {
            EdgeMoveGrip(hovered: active, pressed: dragging)
                .frame(width: 12, height: 36)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(18), spacing: 4), count: columns), spacing: 4) {
                if store.edgeTools.isEmpty {
                    icon("magnifyingglass")
                } else {
                    ForEach(store.edgeTools, id: \.self) { tool in icon(tool.edgeSymbol(mode: mode)) }
                }
            }
            EdgeMoveGrip(hovered: active, pressed: dragging)
                .frame(width: 12, height: 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color(red: 0.08, green: 0.105, blue: 0.19).opacity(dragging ? 1 : 0.93),
                    in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(active ? .white : .white.opacity(0.58),
                                                            lineWidth: active ? 1.5 : 0.75)
        }
        .shadow(color: .black.opacity(active ? 0.48 : 0.26), radius: active ? 8 : 5, y: 4)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 12, weight: .medium)).frame(width: 18, height: 18)
    }

    private var desktop: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(red: 0.19, green: 0.17, blue: 0.51),
                                    Color(red: 0.38, green: 0.62, blue: 0.9)],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
                .frame(width: 356, height: 182)
            Ellipse().fill(Color(red: 0.09, green: 0.13, blue: 0.32).opacity(0.9))
                .frame(width: 468, height: 273).offset(x: -144, y: -111).blur(radius: 14)
            Ellipse().fill(LinearGradient(colors: [Color(red: 0.31, green: 0.26, blue: 0.75),
                                                   Color(red: 0.52, green: 0.79, blue: 1)],
                                          startPoint: .bottomLeading, endPoint: .topTrailing))
                .frame(width: 366, height: 225).offset(x: -114, y: -99).blur(radius: 6)
            Rectangle().fill(.white.opacity(0.26)).frame(height: 11)
        }
        .frame(width: 356, height: 182, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color(white: 0.08), lineWidth: 5) }
        .shadow(color: .black.opacity(0.15), radius: 8, y: 5)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct EdgeMoveGrip: View {
    let hovered: Bool
    let pressed: Bool

    var body: some View {
        Capsule().fill(.white.opacity(pressed ? 1 : hovered ? 0.95 : 0.72))
            .frame(width: pressed ? 5 : hovered ? 4 : 3, height: 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(pressed ? 0.75 : hovered ? 0.6 : 0.35), in: Capsule())
            .contentShape(Rectangle())
    }
}
