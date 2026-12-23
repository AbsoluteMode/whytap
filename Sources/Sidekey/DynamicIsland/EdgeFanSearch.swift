import SwiftUI

// WHY: docs/decisions/2026-12-24-edge-search.md
/// An empty field shows the saved viewport. A query with zero matches
/// shows the empty state, never the first saved command.
struct EdgeFanSearch: Equatable {
    let id = UUID()
    var savedOffset: Int
    private(set) var query = ""
    private(set) var matches: [HoverTool]?
    private(set) var selected: HoverTool?

    mutating func setQuery(_ value: String) {
        query = value
        matches = IslandHoverToolSearch.isFiltering(value) ? IslandHoverToolSearch.results(for: value) : nil
        selected = matches?.first { !$0.isComingSoon }
    }

    mutating func select(_ tool: HoverTool) {
        if matches?.contains(tool) == true && !tool.isComingSoon { selected = tool }
    }

    mutating func step(_ delta: Int, in window: EdgeFanWindow) -> Int {
        guard let choices = matches?.filter({ !$0.isComingSoon }), !choices.isEmpty else { return window.offset }
        let current = selected.flatMap { choices.firstIndex(of: $0) } ?? 0
        guard let index = IslandHoverToolSearch.nextSelection(current: current, direction: delta, count: choices.count)
        else { return window.offset }
        selected = choices[index]
        return window.offsetRevealing(choices[index])
    }

    mutating func scrolled(to offset: Int, in window: EdgeFanWindow) {
        guard let matches else { savedOffset = offset; return }
        let page = window.tools(at: offset)
        if let selected, page.contains(selected) { return }
        let visible = page.filter { matches.contains($0) && !$0.isComingSoon }
        selected = offset > window.offset ? visible.first : visible.last
    }
}

/// One background expands from the loupe. The native editor is mounted once
/// per click and keeps its identity while result buttons change underneath.
struct EdgeFanSearchBar: View {
    @ObservedObject var model: EdgeFanModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let open = model.search != nil
        let hover = model.hovered == .search && model.lift == nil
        let large = hover && !open && !reduceMotion
        let rect = model.layout.rect(.search, open: true, magnified: large)
        let radius = EdgeFanLayout.toolRadius + (large ? 1 : 0)
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let window = model.layout.window
        let showMeter = window.filtering && window.maxOffset > 0
        ZStack {
            if let search = model.search {
                IslandHoverSearchField(
                    text: Binding(get: { model.search?.query ?? "" }, set: { value in
                        if model.search?.id == search.id { model.editQuery(value) }
                    }),
                    onFocusChange: { _ in }, onCommand: { command in
                        if model.search?.id == search.id { model.searchCommand(command) }
                    },
                    takeFocusRequest: { model.takeSearchFocus(search.id) }, placeholder: "Search tools")
                    .switchLayoutOnTyping()
                    .id(search.id)
                    .frame(height: IslandHoverToolSearch.fieldHeight)
                    .padding(.leading, 5)
                    .padding(.trailing, showMeter ? 11 : 5)
                    // AppKit lays out the full text before the capsule has room.
                    // Fade in the paint after the leading inset clears the mask.
                    // Mount the editor immediately so it takes the first key.
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .opacity.animation(.easeInOut(duration: 0.10).delay(0.15)),
                        removal: .identity))
                if showMeter {
                    EdgeFanScrollMark(layout: model.layout, inSearch: true)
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
            IslandHoverBackdropView(backdrop: IslandHoverBackdropPolicy.backdrop(
                nativeGlassAvailable: IslandHoverGlass.usesNativeLiquidGlass,
                reduceTransparency: reduceTransparency), cornerRadius: radius)
            shape.fill(EdgeControlSurface.tint(opaque: reduceTransparency))
            EdgeControlSurface(radius: radius, highlighted: hover, pressed: model.pressed == .search)
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(hover ? 0.30 : 0.22), radius: hover ? 7 : 5, y: 2)
        .position(x: rect.midX, y: model.layout.size.height - rect.midY)
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: hover)
        .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: open)
    }
}
