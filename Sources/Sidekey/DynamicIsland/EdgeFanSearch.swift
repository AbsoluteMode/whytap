import SwiftUI

// WHY: docs/decisions/2026-12-24-edge-search.md
/// An empty field shows the saved viewport. A query with zero matches
/// shows the empty state, never the first saved command.
struct EdgeFanSearch: Equatable {
    let id = UUID()
    var savedOffset: Int
    private(set) var query = ""
    private(set) var results: EdgeToolSearch.Results?
    var matches: [HoverTool]? { results?.tools }
    private(set) var selectedTarget: EdgeFanTarget?
    var selected: HoverTool? { selectedTarget?.toolValue }

    mutating func setQuery(_ value: String, recording: Bool = false, includesLumi: Bool = false) {
        query = value
        results = EdgeToolSearch.results(for: value, includesLumi: includesLumi).map { matches in
            let commands = matches.commands.filter { !recording || $0 != .tool(.meetingRecord) }
            return EdgeToolSearch.Results(commands: commands, shotQuery: matches.shotQuery)
        }
        selectedTarget = results?.commands.first(where: \.selectable)
    }

    mutating func select(_ tool: HoverTool) {
        selectTarget(.tool(tool))
    }

    mutating func selectTarget(_ target: EdgeFanTarget) {
        if results?.commands.contains(target) == true && target.selectable { selectedTarget = target }
    }

    mutating func step(_ delta: Int, in window: EdgeFanWindow) -> Int {
        let choices = window.allCommands.filter(\.selectable)
        guard !choices.isEmpty else { return window.offset }
        if let selectedTarget, let current = choices.firstIndex(of: selectedTarget),
           let index = IslandHoverToolSearch.nextSelection(current: current, direction: delta, count: choices.count) {
            self.selectedTarget = choices[index]
        } else {
            // With no query, the first arrow starts on the page already
            // under the user's eyes, including after scrolling with a mouse.
            let page = window.commands.filter(choices.contains)
            selectedTarget = delta > 0 ? (page.first ?? choices.first) : (page.last ?? choices.last)
        }
        guard let selectedTarget else { return window.offset }
        let offset = window.offsetRevealing(selectedTarget)
        if matches == nil { savedOffset = offset }
        return offset
    }

    mutating func scrolled(to offset: Int, in window: EdgeFanWindow) {
        if matches == nil { savedOffset = offset }
        let page = window.commands(at: offset)
        if let selectedTarget, page.contains(selectedTarget) { return }
        guard let results else { selectedTarget = nil; return }
        let visible = page.filter { results.commands.contains($0) && $0.selectable }
        selectedTarget = offset > window.offset ? visible.first : visible.last
    }
}

/// Keep the same dark surface behind the loupe and the native editor as results change.
struct EdgeFanSearchBar: View {
    @ObservedObject var model: EdgeFanModel

    var body: some View {
        EdgeFanSearchContent(model: model, search: model.search, layout: model.layout,
                            hover: model.hovered == .search && model.lift == nil,
                            pressed: model.pressed == .search)
    }
}

/// Moving across other buttons leaves the native field and its binding alone.
private struct EdgeFanSearchContent: View {
    let model: EdgeFanModel
    let search: EdgeFanSearch?
    let layout: EdgeFanLayout
    let hover: Bool
    let pressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let open = search != nil
        let large = hover && !open && !reduceMotion
        let rect = layout.rect(.search, open: true, magnified: large)
        let radius = EdgeFanLayout.toolRadius + (large ? 1 : 0)
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let window = layout.window
        let showMeter = window.filtering && window.maxOffset > 0
        ZStack {
            if let search {
                IslandHoverSearchField(
                    text: Binding(get: { model.search?.query ?? "" }, set: { value in
                        if model.search?.id == search.id { model.editQuery(value) }
                    }),
                    onFocusChange: { _ in }, onCommand: { command in
                        if model.search?.id == search.id { model.searchCommand(command) }
                    },
                    takeFocusRequest: { model.takeSearchFocus(search.id) }, placeholder: "Search tools",
                    edgeStyle: true, makeField: model.makeSearchField)
                    .switchLayoutOnTyping()
                    .id(search.id)
                    .frame(height: IslandHoverToolSearch.fieldHeight)
                    .padding(.leading, 5)
                    .padding(.trailing, showMeter ? 11 : 5)
                    .transition(.identity)
                if showMeter {
                    EdgeFanScrollMark(layout: layout, inSearch: true)
                }
            } else {
                Button {
                    model.activate(.search)
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: large ? 15 : 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(hover ? 1 : 0.86))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search all tools")
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.07))))
            }
        }
        .frame(width: rect.width, height: rect.height)
        .background {
            ZStack {
                if !open {
                    IslandHoverBackdropView(backdrop: IslandHoverBackdropPolicy.backdrop(
                        nativeGlassAvailable: IslandHoverGlass.usesNativeLiquidGlass,
                        reduceTransparency: reduceTransparency), cornerRadius: radius)
                }
                // An editor can sit directly over text from the underlying app.
                shape.fill(EdgeControlSurface.tint(opaque: open || reduceTransparency))
                EdgeControlSurface(radius: radius, highlighted: hover, pressed: pressed)
            }
            .clipShape(shape)
            .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(hover ? 0.30 : 0.22), radius: hover ? 7 : 5, y: 2)
        .position(x: rect.midX, y: layout.size.height - rect.midY)
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: hover)
        .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: open)
    }
}
