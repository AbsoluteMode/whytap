// Sources/Sidekey/Settings/HoverLayoutStore.swift
import Combine
import Foundation

/// Legacy tool order is retained for older clients and slot shortcut
/// migration. The fan, Settings and application controls use `edgeTools`.
@MainActor
final class HoverLayoutStore: ObservableObject {

    static let shared = HoverLayoutStore()

    nonisolated static let defaultsKey = "sidekey.b2b.hover.layout"
    nonisolated static let columns = 3

    static let defaultSlots: [HoverTool] = [
        .inputLang, .notes, .meetingRecord, .hotkeys, .monitor, .settings
    ]

    @Published private(set) var slots: [HoverTool]
    nonisolated static let edgeKey = "sidekey.dynamicIsland.edgeShortcuts"
    @Published private(set) var edgeSelection: [HoverTool]?

    /// Only a missing selection inherits the legacy order. An empty array
    /// is an explicit choice, including on restore and live sync.
    var edgeTools: [HoverTool] { edgeSelection ?? slots }

    func toggleEdgeTool(_ tool: HoverTool) {
        var tools = edgeTools
        if let index = tools.firstIndex(of: tool) { tools.remove(at: index) }
        else if !tool.isComingSoon { tools.append(tool) }
        else { return }
        saveEdgeTools(tools)
    }

    /// The caller acts on tool identities, not the indices in a scrolled window.
    @discardableResult
    func removeEdgeTool(_ tool: HoverTool) -> Bool {
        guard edgeTools.contains(tool) else { return false }
        saveEdgeTools(edgeTools.filter { $0 != tool })
        return true
    }

    @discardableResult
    func moveEdgeTool(_ source: HoverTool, to target: HoverTool, in window: EdgeFanWindow) -> Bool {
        guard window.selection == edgeTools, let tools = window.moving(source, to: target) else { return false }
        saveEdgeTools(tools)
        return true
    }

    /// Application controls count positions without the Settings shortcut.
    /// Keep its presence and placement, even when it isn't the last button.
    @discardableResult
    func placeToolboxTool(_ tool: HoverTool, at index: Int) -> Bool {
        guard tool != .settings else { return false }
        let current = edgeTools
        var tools = current.filter { $0 != .settings && $0 != tool }
        guard (0...tools.count).contains(index) else { return false }
        tools.insert(tool, at: index)
        if let settings = current.firstIndex(of: .settings) {
            tools.insert(.settings, at: current.last == .settings ? tools.count : settings)
        }
        guard current != tools else { return false }
        saveEdgeTools(tools)
        return true
    }

    private func saveEdgeTools(_ tools: [HoverTool]) {
        if tools == slots {
            edgeSelection = nil
            defaults.removeObject(forKey: Self.edgeKey)
        } else {
            edgeSelection = tools
            defaults.set(tools.map(\.rawValue), forKey: Self.edgeKey)
        }
    }

    private static func loadEdgeSelection(from defaults: UserDefaults) -> [HoverTool]? {
        guard let raw = defaults.stringArray(forKey: edgeKey) else { return nil }
        var seen = Set<HoverTool>()
        return raw.compactMap(HoverTool.init(rawValue:)).filter { seen.insert($0).inserted }
    }

    var lockSlotIndex: Int { slots.count - 1 }

    private let defaults: UserDefaults

    /// Production uses `UserDefaults.standard`. Tests pass an isolated suite.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.slots = Self.loadSlots(from: defaults)
        self.edgeSelection = Self.loadEdgeSelection(from: defaults)
    }

    /// Settings sync wrote another Mac's layout: show it.
    func reloadFromDefaults() {
        let loaded = Self.loadSlots(from: defaults)
        if loaded != slots { slots = loaded }
        let edge = Self.loadEdgeSelection(from: defaults)
        if edge != edgeSelection { edgeSelection = edge }
        externalReloads.send()
    }

    /// Fires on every reload from the defaults (Settings Sync), even when
    /// the loaded order equals the one on screen: an island drag's unsaved
    /// preview must yield to it.
    let externalReloads = PassthroughSubject<Void, Never>()

    // MARK: - Legacy Toolbox layout

    /// Replace the tool at `index` with `tool`.
    /// Silently ignores: the locked index, duplicate tools, out-of-bounds.
    func setSlot(_ index: Int, to tool: HoverTool) {
        guard slots.indices.contains(index) else { return }
        guard index != lockSlotIndex, tool != .settings else { return }
        guard !slots.contains(tool) else { return }
        var updated = slots
        updated[index] = tool
        slots = updated
        persist()
    }

    /// Insert a new tool, or move an existing tool to the target position.
    /// Dragging onto the empty editor target uses `lockSlotIndex` to append.
    /// `persist: false` moves the tool on screen only: an island drag saves
    /// once, when the tool is let go (`saveLayout()`).
    @discardableResult
    func placeTool(_ tool: HoverTool, at index: Int, persist save: Bool = true) -> Bool {
        guard tool != .settings, index >= 0, index <= lockSlotIndex else { return false }
        var updated = slots
        if let previous = updated.firstIndex(of: tool) {
            updated.remove(at: previous)
        }
        updated.insert(tool, at: min(index, updated.count - 1))
        guard updated != slots else { return false }
        slots = updated
        if save { persist() }
        return true
    }

    /// Saves the order on screen (after an island drag moved it unsaved).
    func saveLayout() { persist() }

    @discardableResult
    func removeTool(_ tool: HoverTool) -> Bool {
        guard Self.canUnpin(tool), slots.contains(tool) else { return false }
        slots.removeAll { $0 == tool }
        persist()
        return true
    }

    // MARK: - Legacy pin / unpin

    /// Settings is the way back to every other tool, so it always stays.
    nonisolated static func canUnpin(_ tool: HoverTool) -> Bool { tool != .settings }

    /// Tools the island does not show, in catalog order (Settings never).
    nonisolated static func unpinnedTools(from slots: [HoverTool]) -> [HoverTool] {
        HoverTool.allCases.filter { $0 != .settings && !slots.contains($0) }
    }

    var unpinnedTools: [HoverTool] { Self.unpinnedTools(from: slots) }

    /// The legacy layout always keeps Settings last.
    @discardableResult
    func pin(_ tool: HoverTool) -> Bool {
        guard Self.canUnpin(tool), !slots.contains(tool) else { return false }
        return placeTool(tool, at: lockSlotIndex)
    }

    /// Takes a tool out of the island. Its own shortcut keeps working and
    /// search still finds it; Settings cannot be removed.
    @discardableResult
    func unpin(_ tool: HoverTool) -> Bool { removeTool(tool) }

    /// Applies exactly the selected helpers, without
    /// padding with tools the user did not choose or truncating their choice.
    /// `persist: false` restores an island drag's cancelled preview on screen
    /// only, so a cancel never writes (or creates) the saved layout.
    func replaceEditableSlots(with tools: [HoverTool], persist save: Bool = true) {
        slots = Self.normalized(tools)
        if save { persist() }
    }

    // MARK: - Persistence

    private func persist() {
        defaults.set(slots.map(\.rawValue), forKey: Self.defaultsKey)
    }

    // MARK: - Loading & normalization

    private static func loadSlots(from defaults: UserDefaults) -> [HoverTool] {
        guard let raw = defaults.stringArray(forKey: defaultsKey) else {
            return defaultSlots
        }
        return normalized(raw.compactMap { HoverTool(rawValue: $0) })
    }

    private static func normalized(_ tools: [HoverTool]) -> [HoverTool] {
        var seen = Set<HoverTool>()
        return tools.filter { $0 != .settings && seen.insert($0).inserted } + [.settings]
    }
}
