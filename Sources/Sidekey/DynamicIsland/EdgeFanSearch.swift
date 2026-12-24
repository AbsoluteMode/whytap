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
    private(set) var selected: HoverTool?

    mutating func setQuery(_ value: String) {
        query = value
        results = EdgeToolSearch.results(for: value)
        selected = matches?.first { !$0.isComingSoon }
    }

    mutating func select(_ tool: HoverTool) {
        if matches?.contains(tool) == true && !tool.isComingSoon { selected = tool }
    }

    mutating func step(_ delta: Int, in window: EdgeFanWindow) -> Int {
        let choices = (matches ?? window.allTools).filter { !$0.isComingSoon }
        guard !choices.isEmpty else { return window.offset }
        if let selected, let current = choices.firstIndex(of: selected),
           let index = IslandHoverToolSearch.nextSelection(current: current, direction: delta, count: choices.count) {
            self.selected = choices[index]
        } else {
            // With no query, the first arrow starts on the page already
            // under the user's eyes, including after scrolling with a mouse.
            let page = window.tools.filter(choices.contains)
            selected = delta > 0 ? (page.first ?? choices.first) : (page.last ?? choices.last)
        }
        guard let selected else { return window.offset }
        let offset = window.offsetRevealing(selected)
        if matches == nil { savedOffset = offset }
        return offset
    }

    mutating func scrolled(to offset: Int, in window: EdgeFanWindow) {
        if matches == nil { savedOffset = offset }
        let page = window.tools(at: offset)
        if let selected, page.contains(selected) { return }
        guard let matches else { selected = nil; return }
        let visible = page.filter { matches.contains($0) && !$0.isComingSoon }
        selected = offset > window.offset ? visible.first : visible.last
    }
}

/// Only the closed loupe has a surface. Keep the editor mounted while results change.
struct EdgeFanSearchBar: View {
    @ObservedObject var model: EdgeFanModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let open = model.search != nil
        let hover = model.hovered == .search && model.lift == nil
        let large = hover && !open && !reduceMotion
        let ink: Color = model.searchScheme == .dark ? .white : .black
        let contrast: Color = model.searchScheme == .dark ? .black : .white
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
                    takeFocusRequest: { model.takeSearchFocus(search.id) }, placeholder: "Search tools",
                    lineScheme: model.searchScheme)
                    .switchLayoutOnTyping()
                    .id(search.id)
                    .frame(height: IslandHoverToolSearch.fieldHeight)
                    .padding(.leading, 5)
                    .padding(.trailing, showMeter ? 11 : 5)
                    .transition(.identity)
                if showMeter {
                    EdgeFanScrollMark(layout: model.layout, inSearch: true, ink: ink)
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
        .background(alignment: .bottom) {
            if open {
                LinearGradient(stops: [
                    .init(color: ink, location: 0),
                    .init(color: ink, location: 0.45),
                    .init(color: ink.opacity(0), location: 1)
                ], startPoint: .leading, endPoint: .trailing)
                .frame(height: 1)
                .padding(.horizontal, 13)
                .padding(.bottom, 1)
                .opacity(hover ? 1 : 0.72)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else {
                ZStack {
                    IslandHoverBackdropView(backdrop: IslandHoverBackdropPolicy.backdrop(
                        nativeGlassAvailable: IslandHoverGlass.usesNativeLiquidGlass,
                        reduceTransparency: reduceTransparency), cornerRadius: radius)
                    shape.fill(EdgeControlSurface.tint(opaque: reduceTransparency))
                    EdgeControlSurface(radius: radius, highlighted: hover, pressed: model.pressed == .search)
                }
                .clipShape(shape)
                .transition(.identity)
            }
        }
        // A window under the line can have the opposite appearance.
        .shadow(color: open ? contrast.opacity(0.9) : .clear, radius: 0.65)
        .shadow(color: open ? contrast.opacity(0.65) : .black.opacity(hover ? 0.30 : 0.22),
                radius: open ? 1.6 : hover ? 7 : 5, y: open ? 0.5 : 2)
        .position(x: rect.midX, y: model.layout.size.height - rect.midY)
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: hover)
        .animation(reduceMotion ? nil : .smooth(duration: 0.23), value: open)
    }
}
