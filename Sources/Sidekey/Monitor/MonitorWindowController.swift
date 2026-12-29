import AppKit
import Charts
import Combine
import SwiftUI

/// A task link and a picker selection always resolve the same live ID. Never
/// enumerate directory paths in Tasks or start a server poll to build a menu.
@MainActor
enum DashPresenter {
    static func choices() async -> [(id: String, title: String)] {
        await choices(in: MonitorStore())
    }

    static func choices(in store: MonitorStore) async -> [(id: String, title: String)] {
        await store.reloadFiles()
        var result: [(id: String, title: String)] = []
        if store.serverStatusListed { result.append((MonitorStore.serverStatusID, "Server status")) }
        result += store.dashboards.map { ($0.id, $0.title) }
        return result
    }

    static func open(id: String) {
        MonitorWindowController.shared.show(id: id)
    }
}

enum DashWindowLayout {
    /// A small gap keeps the resize edges reachable even with an oversized document.
    static func frame(content: CGSize, titleBar: CGFloat, visible: CGRect,
                      keepingTopOf prior: CGRect? = nil) -> CGRect {
        let gap = min(20, min(visible.width, visible.height) / 16)
        let bounds = visible.insetBy(dx: gap, dy: gap)
        let width = min(bounds.width, max(160, ceil(content.width)))
        let height = min(bounds.height, max(48, ceil(content.height)) + titleBar)
        let x = prior?.minX ?? (bounds.midX - width / 2)
        let y = prior.map { $0.maxY - height } ?? (bounds.midY - height / 2)
        return CGRect(x: max(bounds.minX, min(floor(x), bounds.maxX - width)),
                      y: max(bounds.minY, min(floor(y), bounds.maxY - height)),
                      width: width, height: height)
    }
}

/// One document per presentation. Content controls its natural height until
/// the user takes over sizing. No persistent sidebar competes with the board.
// WHY: docs/decisions/2026-12-26-dash-handoff.md
@MainActor
final class MonitorWindowController: NSWindowController, NSWindowDelegate {
    static let shared = MonitorWindowController()
    private let store: MonitorStore
    private var opening: Task<Void, Never>?
    private var titleUpdates: AnyCancellable?
    private var presentation: UUID?
    private var currentID: String?
    private var userSized = false
    private var measured = false
    private var moved = false

    init(store: MonitorStore? = nil) {
        self.store = store ?? MonitorStore()
        super.init(window: nil)
    }

    required init?(coder: NSCoder) { nil }

    func show(id: String) {
        prepare(id: id) { window in
            NSApp.activate(ignoringOtherApps: true)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Keep the current document live until its replacement is ready. Only
    /// the latest request may configure or bring the window to the front.
    @discardableResult
    func prepare(id: String, present: @escaping (NSWindow) -> Void = { _ in }) -> Task<Void, Never> {
        opening?.cancel()
        let request = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await store.reloadFiles()
            guard !Task.isCancelled else { return }
            present(configure(id: id))
        }
        opening = request
        return request
    }

    private func configure(id: String) -> NSWindow {
        if currentID == id, let window, window.isVisible { return window }
        titleUpdates = nil
        store.stop()
        let board = store.dashboards.first { $0.id == id }
        let server = id == MonitorStore.serverStatusID
        let content = CGSize(width: board?.preferredWidth ?? (server ? 620 : 360),
                             height: board?.preferredHeight ?? (server ? 520 : 180))
        let window: NSWindow
        if isWindowLoaded, let existing = self.window {
            window = existing
        } else {
            window = makeWindow()
            self.window = window
        }
        let key = UUID()
        presentation = key
        currentID = id
        userSized = false
        measured = false
        moved = false
        titleUpdates = store.$dashboards.map { boards -> String in
            guard let live = boards.first(where: { $0.id == id }) else {
                return server ? "Server status" : "Dash"
            }
            if live.html != nil, live.updatedAt != nil, live.freshness(at: Date()) == .stale {
                return live.title + " · Stale"
            }
            return live.title
        }.removeDuplicates().sink { [weak window] title in window?.title = title }
        window.sharingType = PrivacyPreferences.shared.screenshotProtectionEnabled ? .none : .readOnly
        let host = NSHostingView(rootView: DashDocument(store: store, id: id) { [weak self] height in
            self?.fit(height: height, for: key)
        })
        host.sizingOptions = []
        window.contentView = host
        let target = DashWindowLayout.frame(content: content, titleBar: titleBar(of: window),
                                            visible: IslandScreenResolver.currentVisibleFrame())
        window.setFrame(target, display: true)
        store.start(pollServers: server)
        return window
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 160, height: 48)
        window.isReleasedWhenClosed = false
        SidekeyWindowChrome.configureHoverOverlayPolicy(window)
        window.titlebarSeparatorStyle = .none
        window.delegate = self
        return window
    }

    private func titleBar(of window: NSWindow) -> CGFloat {
        window.frame.height - window.contentRect(forFrameRect: window.frame).height
    }

    private func fit(height: CGFloat, for key: UUID) {
        guard presentation == key, let window, height.isFinite, height > 0,
              !userSized, !window.inLiveResize, !window.styleMask.contains(.fullScreen) else { return }
        let frame = DashWindowLayout.frame(content: CGSize(width: window.frame.width, height: height),
            titleBar: titleBar(of: window),
            visible: window.screen?.visibleFrame ?? IslandScreenResolver.currentVisibleFrame(),
            keepingTopOf: measured || moved ? window.frame : nil)
        measured = true
        if frame != window.frame { window.setFrame(frame, display: true) }
    }

    func windowWillMove(_ notification: Notification) { moved = true }
    func windowWillStartLiveResize(_ notification: Notification) { userSized = true }
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        userSized = true
        return true
    }

    func windowWillClose(_ notification: Notification) {
        opening?.cancel()
        opening = nil
        titleUpdates = nil
        presentation = nil
        currentID = nil
        store.stop()
        (notification.object as? NSWindow)?.contentView = nil
    }
}

struct DashDocument: View {
    @ObservedObject var store: MonitorStore
    let id: String
    let onHeight: (CGFloat) -> Void

    var body: some View {
        if id == MonitorStore.serverStatusID && store.serverStatusListed {
            GeometryReader { proxy in
                MonitorServersView(store: store, allowsOpeningFolder: false,
                                   compactPresentation: proxy.size.width < 480)
                    .padding(proxy.size.width < 480 ? 10 : 0)
            }
        } else if let dashboard = store.dashboards.first(where: { $0.id == id }) {
            if let html = dashboard.html {
                DashWebView(html: html, onHeight: onHeight)
            } else {
                GeometryReader { proxy in
                    MonitorCustomDashboardView(dashboard: dashboard, showsTitle: false,
                                               compactPresentation: proxy.size.width < 320)
                        .padding(proxy.size.width < 320 ? 10 : 0)
                }
            }
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.slash").font(.title2).foregroundStyle(.secondary)
                    Text("Dash unavailable").font(.headline)
                    Text("Restore this board or choose another one in Tasks.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(20)
            }
        }
    }
}

struct MonitorServersView: View {
    @ObservedObject var store: MonitorStore
    var allowsOpeningFolder = true
    var showsHeader = true
    var compactPresentation = false
    private var groups: [String] { Array(Set(store.readings.map { $0.server.group })).sorted() }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: compactPresentation ? 12 : 18) {
                    if showsHeader {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Server status").font(.title2.weight(.semibold))
                                Text("Read-only SSH metrics · refresh every \(Int(store.refreshSeconds))s while open")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Refresh") { store.requestRefresh() }
                        }
                    }
                    if let error = store.serverError {
                        Text(error).font(compactPresentation ? .caption : .body).foregroundStyle(.orange)
                    }
                    if store.readings.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("No servers connected").font(.headline)
                            Text("Ask your agent to add servers.json to the Monitor folder using existing SSH aliases or credential references. Passwords do not belong in dashboard files.")
                                .font(compactPresentation ? .system(size: 12) : .body)
                                .foregroundStyle(.secondary)
                            if allowsOpeningFolder {
                                Button("Open Monitor folder") { NSWorkspace.shared.open(store.root) }
                            } else {
                                Text(store.root.appendingPathComponent("servers.json").path)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(compactPresentation ? 12 : 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                    }
                    ForEach(groups, id: \.self) { group in
                        Text(group).font(.headline)
                        ForEach(store.readings.filter { $0.server.group == group }) { reading in
                            MonitorServerCard(reading: reading, now: context.date,
                                              staleAfter: max(45, store.refreshSeconds * 3),
                                              compactPresentation: compactPresentation)
                        }
                    }
                }
                .padding(compactPresentation ? 0 : 22)
            }
        }
    }
}

private struct MonitorServerCard: View {
    let reading: MonitorServerReading
    let now: Date
    let staleAfter: Double
    var compactPresentation = false
    private var status: String { reading.status(at: now, staleAfter: staleAfter) }

    var body: some View {
        VStack(alignment: .leading, spacing: compactPresentation ? 10 : 14) {
            HStack(alignment: compactPresentation ? .top : .center, spacing: compactPresentation ? 8 : nil) {
                Text(reading.server.name)
                    .font(compactPresentation ? .system(size: 12, weight: .semibold) : .headline)
                    .lineLimit(compactPresentation ? 2 : nil)
                    .layoutPriority(compactPresentation ? 1 : 0)
                Spacer()
                if reading.refreshing { ProgressView().controlSize(.small) }
                Text(status).font(.caption.weight(.semibold))
                    .foregroundStyle(status == "Live" ? .green : .orange)
                    .fixedSize(horizontal: compactPresentation, vertical: false)
            }
            if let metrics = reading.metrics {
                if compactPresentation {
                    VStack(spacing: 6) {
                        compactStat("CPU", String(format: "%.1f%%", metrics.cpuPercent))
                        compactStat("RAM", "\(gib(metrics.memoryUsedBytes)) / \(gib(metrics.memoryTotalBytes)) GiB")
                        compactStat("Load (1 min)", String(format: "%.2f", metrics.load1))
                    }
                } else {
                    HStack(spacing: 24) {
                        stat("CPU", String(format: "%.1f%%", metrics.cpuPercent))
                        stat("RAM", "\(gib(metrics.memoryUsedBytes)) / \(gib(metrics.memoryTotalBytes)) GiB")
                        stat("Load (1 min)", String(format: "%.2f", metrics.load1))
                    }
                }
                ProgressView(value: metrics.memoryUsedBytes / metrics.memoryTotalBytes)
                    .tint(.accentColor).accessibilityLabel("Memory usage")
                ForEach(metrics.gpus, id: \.index) { gpu in
                    if compactPresentation {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(gpu.name).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            compactStat("GPU \(gpu.index)", String(format: "%.0f%%", gpu.utilizationPercent))
                            compactStat("VRAM", String(format: "%.1f / %.1f GiB", gpu.memoryUsedMiB / 1024,
                                                       gpu.memoryTotalMiB / 1024))
                        }
                    } else {
                        HStack {
                            stat("GPU \(gpu.index) · \(gpu.name)", String(format: "%.0f%%", gpu.utilizationPercent))
                            Spacer()
                            stat("VRAM", String(format: "%.1f / %.1f GiB", gpu.memoryUsedMiB / 1024,
                                                 gpu.memoryTotalMiB / 1024))
                        }
                    }
                }
                if metrics.gpus.isEmpty {
                    Text(metrics.gpuState == "unavailable" ? "GPU telemetry unavailable" : "NVIDIA GPU telemetry is not installed or supported")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let date = reading.observedAt {
                    HStack(spacing: 4) {
                        Text(status == "Stale" ? "Last successful reading" : "Updated")
                        Text(date, style: .relative)
                        Text("ago")
                    }.font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(reading.refreshing ? "Connecting…" : "Metrics could not be fetched. Check SSH access, VPN and local collector tools.")
                    .font(compactPresentation ? .system(size: 12) : .callout).foregroundStyle(.secondary)
            }
            if reading.refreshFailed, reading.metrics != nil {
                Text("Refresh failed. Values above are from the last successful reading.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(compactPresentation ? 12 : 18)
        .frame(maxWidth: compactPresentation ? .infinity : nil, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.body, design: .monospaced).weight(.semibold))
        }
    }

    private func compactStat(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            Text(value).font(.system(size: 12, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func gib(_ bytes: Double) -> String { String(format: "%.1f", bytes / 1_073_741_824) }
}

struct MonitorCustomDashboardView: View {
    let dashboard: MonitorDashboard
    var showsTitle = true
    var compactPresentation = false

    var body: some View {
        if let value = dashboard.standaloneValue {
            Text(verbatim: value)
                .font(.system(size: 32, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            standardDashboard
        }
    }

    private var standardDashboard: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if showsTitle { Text(dashboard.title).font(.title2.weight(.semibold)) }
                    if !dashboard.subtitle.isEmpty {
                        Text(dashboard.subtitle).font(compactPresentation ? .system(size: 12) : .body)
                            .foregroundStyle(.secondary)
                    }
                    Text(dashboard.freshness(at: context.date).rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(dashboard.freshness(at: context.date) == .live ? .green : .orange)
                    if let date = dashboard.updatedAt {
                        Text("Snapshot: \(date.formatted())").font(.caption).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: compactPresentation ? [GridItem(.flexible(minimum: 0))]
                              : [GridItem(.adaptive(minimum: 230))], spacing: 12) {
                        ForEach(dashboard.widgets) { widget in
                            MonitorWidgetView(widget: widget, compactPresentation: compactPresentation)
                        }
                    }
                }
                .padding(compactPresentation ? 0 : 22)
            }
        }
    }
}

private struct MonitorWidgetView: View {
    let widget: MonitorWidget
    var compactPresentation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(widget.title).font(compactPresentation ? .system(size: 12, weight: .semibold) : .headline)
            switch widget.kind {
            case .metric:
                if compactPresentation {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(widget.value ?? "—").font(.system(size: 20, weight: .semibold)).monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        if let unit = widget.unit {
                            Text(unit).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(widget.value ?? "—").font(.title.weight(.semibold)).monospacedDigit()
                        if let unit = widget.unit { Text(unit).foregroundStyle(.secondary) }
                    }
                }
            case .progress:
                if let value = widget.value { Text(value).font(.title3).monospacedDigit() }
                if let progress = widget.progress { ProgressView(value: progress) }
                else { Text("No reading").foregroundStyle(.secondary) }
            case .status:
                Text(widget.value ?? widget.status?.capitalized ?? "Unknown")
                    .foregroundStyle(statusColor)
            case .text:
                Text(widget.value ?? "").textSelection(.enabled)
            case .chart:
                if let points = widget.points, !points.isEmpty {
                    Chart(Array(points.enumerated()), id: \.offset) { item in
                        LineMark(x: .value("Label", item.element.label), y: .value("Value", item.element.value))
                    }.frame(height: 130)
                } else { Text("No readings").foregroundStyle(.secondary) }
            }
            if let detail = widget.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(compactPresentation ? 12 : 16)
        .frame(maxWidth: .infinity, minHeight: compactPresentation ? 0 : 110, alignment: .topLeading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private var statusColor: Color {
        switch widget.status?.lowercased() {
        case "healthy", "ok", "success", "completed": return .green
        case "warning", "stale": return .orange
        case "error", "failed", "critical": return .red
        default: return .secondary
        }
    }
}
