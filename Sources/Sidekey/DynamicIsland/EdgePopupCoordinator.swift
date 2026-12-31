import AppKit
import Combine

/// Geometry only. The meeting, Switch and Case controllers continue to own
/// their deadlines, keyboard handling and decisions. No prompt is completed,
/// rebuilt or made key when a different popup appears.
@MainActor
final class EdgePopupCoordinator {
    static let shared: EdgePopupCoordinator = {
        let coordinator = EdgePopupCoordinator()
        let notifications = IslandNotificationPanel.shared
        coordinator.feedbackFrames = notifications.occupiedFrames
        notifications.onOccupiedFramesChange = { [weak coordinator] in coordinator?.reserveFeedback($0) }
        return coordinator
    }()
    enum Request: CaseIterable {
        case approval, meeting, replacement, adaptive, fileDrop, caseHistory, inputBlocker, copied

        var kind: EdgePopupLayout.Kind {
            switch self {
            case .approval, .meeting, .replacement, .adaptive: .request
            case .fileDrop, .caseHistory, .inputBlocker, .copied: .notification
            }
        }
    }

    private struct Entry {
        weak var panel: NSPanel?
        let size: CGSize
        let reservedSize: CGSize
        let iconWidth: CGFloat?
        let padding: CGFloat
    }

    private var entries: [Request: Entry] = [:]
    // A controller can order its window in after asking for a position.
    // Defer its content, not its lifetime or its decision, on a full screen.
    private var deferred: [Request: (hidden: Bool, ignoresMouse: Bool)] = [:]

    private func setDeferred(_ value: Bool, for request: Request, panel: NSPanel) {
        if value {
            guard deferred[request] == nil else { return }
            deferred[request] = (panel.contentView?.isHidden ?? false, panel.ignoresMouseEvents)
            panel.contentView?.isHidden = true
            panel.ignoresMouseEvents = true
        } else if let state = deferred.removeValue(forKey: request) {
            panel.contentView?.isHidden = state.hidden
            panel.ignoresMouseEvents = state.ignoresMouse
        }
    }

    private var layout: EdgePopupLayout?
    private var followRevision: UInt = 0
    private var hostScreen: IslandScreenDescriptor?
    // Keep the host's inputs stable across a pass. Feeding the result of a
    // temporary displacement back to currentLayout() would move hit targets
    // independently of the window or bounce the panels between two positions.
    private(set) var hostObstacles: [CGRect] = []
    private(set) var translationFrames: [CGRect] = []
    var reflowTranslations: (([CGRect]) -> [CGRect])?
    var reflowTasks: (([CGRect]) -> CGRect?)?
    private var feedbackFrames: [CGRect] = []
    private var arrow: CGRect?
    private var fixed: [CGRect] = []
    private var boundary: CGRect?
    private var arranging = false
    private var updatingAccessories = false
    @Published private(set) var subtitleObstacles: [CGRect] = []
    @Published private(set) var previewObstacles: [CGRect] = []
    var onTranslationChange: (() -> Void)?

    var commandFrames: [CGRect] {
        guard let layout, screen() == hostScreen else { return [] }
        var frames = layout.occupied
        if layout.expanded {
            frames.append(layout.expandedBounds ?? layout.anchor.fanFrame(in: screen().visibleFrame))
        } else if layout.voice {
            frames.append(layout.voiceFrame(in: screen().visibleFrame))
        }
        return frames
    }

    func reserveTranslation(_ frames: [CGRect]) {
        guard !arranging else { return }
        if hostObstacles == frames && translationFrames == frames {
            if reflowTranslations != nil { arrange() }
            return
        }
        hostObstacles = frames
        translationFrames = frames
        // Moving the command host may synchronously call follow(), which
        // already placed every companion around the new translation frames.
        let revision = followRevision
        onTranslationChange?()
        if revision == followRevision { arrange() }
    }

    private var feedback = EdgeFeedback()
    private let screen: @MainActor () -> IslandScreenDescriptor
    var edgeSide: IslandPosition { screen().edge.side }
    private let publish: @MainActor (EdgePopupLayout?, EdgeFeedback) -> Void

    init(screen: @escaping @MainActor () -> IslandScreenDescriptor = { IslandScreenResolver.currentDescriptor() },
         publish: @escaping @MainActor (EdgePopupLayout?, EdgeFeedback) -> Void = {
             IslandNotificationPanel.shared.follow($0, feedback: $1)
         }) {
        self.screen = screen
        self.publish = publish
    }

    func follow(_ layout: EdgePopupLayout?, feedback: EdgeFeedback = EdgeFeedback()) {
        followRevision &+= 1
        hostScreen = layout == nil ? nil : screen()
        self.layout = layout
        self.feedback = feedback
        arrange()
    }

    /// Only the painted surface occupies space. Shadow margins stay transparent
    /// and a hover label grows from the same icon even beside a large command.
    func position(_ panel: NSPanel, for request: Request, size: CGSize,
                  padding: CGFloat = 0, expandedSize: CGSize? = nil, iconWidth: CGFloat? = nil) {
        if entries[request]?.panel !== panel {
            if let old = entries[request]?.panel { setDeferred(false, for: request, panel: old) }
            deferred[request] = nil
        }
        entries[request] = Entry(panel: panel, size: size, reservedSize: expandedSize ?? size,
                                 iconWidth: iconWidth, padding: padding)
        arrange()
    }

    func remove(_ panel: NSPanel, for request: Request) {
        guard entries[request]?.panel === panel else { return }
        setDeferred(false, for: request, panel: panel)
        entries[request] = nil
        arrange()
    }

    /// Timer, Notify and mode can change without the host changing. Update
    /// only the surfaces that follow them, never the notification itself.
    func reserveFeedback(_ frames: [CGRect]) {
        guard feedbackFrames != frames else { return }
        feedbackFrames = frames
        refreshTasks()
    }

    func reserveSubtitleArrow(_ frame: CGRect?) {
        guard arrow != frame else { return }
        arrow = frame
        refreshTasks()
    }

    func refreshTasks() {
        guard !arranging, !updatingAccessories else { return }
        updatingAccessories = true
        defer { updatingAccessories = false }
        var obstacles = fixed + feedbackFrames
        var all = obstacles + translationFrames
        if let boundary { all.append(boundary) }
        if let task = reflowTasks?(all) {
            obstacles.append(task)
            all.append(task)
        }
        // The arrow controller knows its own caption rectangle. It publishes
        // its final position synchronously, before we place row previews.
        let next = translationFrames.isEmpty ? [] : obstacles
        if subtitleObstacles != next { subtitleObstacles = next }
        if let arrow { all.append(arrow) }
        if previewObstacles != all { previewObstacles = all }
    }

    private func arrange() {
        guard !arranging else { return }
        arranging = true
        defer {
            arranging = false
            refreshTasks()
        }
        let display = screen()
        let host = hostScreen == display ? layout : nil
        let area = display.visibleFrame
        var cluster = host ?? EdgePopupLayout(anchor: display.edge)
        fixed = commandFrames
        boundary = host == nil || cluster.expanded ? nil : cluster.boundary(in: area)

        // Preserve a manually positioned window if the request fits beside it.
        // If it cannot fit, reserve the request first and let translations
        // reflow around its actual frame. This also handles a late resize.
        for request in Request.allCases {
            guard let entry = entries[request], let panel = entry.panel else { continue }
            var required = cluster
            func choose(_ size: CGSize) -> CGRect? {
                var preferred = required
                preferred.occupied += hostObstacles
                let target = preferred.place(size, in: area, kind: request.kind, iconWidth: entry.iconWidth)
                if area.contains(target), !preferred.obstacles(in: area).contains(where: target.intersects) {
                    return target
                }
                let slot = required.place(size, in: area, kind: request.kind, iconWidth: entry.iconWidth)
                guard area.contains(slot), !required.obstacles(in: area).contains(where: slot.intersects) else {
                    return nil
                }
                return slot
            }
            var candidate = choose(entry.reservedSize)
            if host != nil, feedback.elapsed != nil, let slot = candidate {
                var trial = cluster
                trial.occupied.append(slot)
                let timer = trial.place(EdgeRecordingReadout.size, in: area, kind: .status)
                if trial.obstacles(in: area).contains(where: timer.intersects) {
                    required.occupied.append(cluster.place(EdgeRecordingReadout.size, in: area, kind: .status))
                    candidate = choose(entry.reservedSize)
                }
            }
            if candidate == nil, entry.size != entry.reservedSize { candidate = choose(entry.size) }
            guard let slot = candidate else {
                setDeferred(true, for: request, panel: panel)
                continue
            }
            setDeferred(false, for: request, panel: panel)
            let y: CGFloat = switch cluster.anchor.side {
            case .top: slot.maxY - entry.size.height
            case .bottom: slot.minY
            case .left, .right: slot.minY + ((slot.height - entry.size.height) / 2).rounded()
            }
            let visible = CGRect(x: cluster.anchor.opensRight ? slot.minX : slot.maxX - entry.size.width,
                                 y: y,
                                 width: entry.size.width, height: entry.size.height)
            let frame = visible.insetBy(dx: -entry.padding, dy: -entry.padding)
            if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
            // AppKit may snap a fractional slot to the window's backing grid.
            let surface = panel.frame.insetBy(dx: entry.padding, dy: entry.padding)
            cluster.occupied.append(surface)
            fixed.append(surface)
        }
        if let reflowTranslations {
            var barriers = cluster.obstacles(in: area)
            // Stop must remain reachable even if a resized caption covers
            // the whole display. Leave it in place if it already fits.
            if host != nil, feedback.elapsed != nil {
                var preferred = cluster
                preferred.occupied += hostObstacles
                let size = EdgeRecordingReadout.size
                let proposed = preferred.place(size, in: area, kind: .status)
                barriers.append(preferred.obstacles(in: area).contains(where: proposed.intersects)
                    ? cluster.place(size, in: area, kind: .status) : proposed)
            }
            translationFrames = reflowTranslations(barriers)
        }
        cluster.occupied += translationFrames
        if host == nil && entries.isEmpty && translationFrames.isEmpty {
            publish(nil, EdgeFeedback())
        } else {
            publish(cluster, host == nil ? EdgeFeedback() : feedback)
        }
    }
}
