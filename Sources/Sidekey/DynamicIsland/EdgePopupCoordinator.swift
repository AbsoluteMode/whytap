import AppKit
import Combine

/// Geometry only. The meeting, Switch and Case controllers continue to own
/// their deadlines, keyboard handling and decisions. No prompt is completed,
/// rebuilt or made key when a different popup appears.
@MainActor
final class EdgePopupCoordinator {
    static let shared = EdgePopupCoordinator()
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
        let padding: CGFloat
    }

    private var entries: [Request: Entry] = [:]
    private var layout: EdgePopupLayout?
    private var followRevision: UInt = 0
    private var hostScreen: IslandScreenDescriptor?
    private(set) var translationFrames: [CGRect] = []
    private var lumiFrame: CGRect?

    /// The floating conversation owns its frame and close hint. Only reserve
    /// that geometry here, so laying it out never collides with itself.
    func reserveLumi(_ frame: CGRect?) {
        guard lumiFrame != frame else { return }
        lumiFrame = frame
        arrange()
    }

    /// Captions can sit anywhere. Let their return button yield to an
    /// expanded menu, voice strip or prompt without moving those surfaces.
    @Published private(set) var subtitleObstacles: [CGRect] = []
    var onTranslationChange: (() -> Void)?
    var commandFrames: [CGRect] {
        guard let layout, screen() == hostScreen else { return [] }
        guard layout.voice, !layout.expanded else { return layout.occupied }
        let input = layout.anchor.inputLayout(in: screen().visibleFrame)
        return layout.occupied + [input.strip(width: input.maximumWidth)]
    }

    func reserveTranslation(_ frames: [CGRect]) {
        guard translationFrames != frames else { return }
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
                  padding: CGFloat = 0, expandedSize: CGSize? = nil) {
        entries[request] = Entry(panel: panel, size: size,
                                 reservedSize: expandedSize ?? size, padding: padding)
        arrange()
    }

    func remove(_ panel: NSPanel, for request: Request) {
        guard entries[request]?.panel === panel else { return }
        entries[request] = nil
        arrange()
    }

    private func arrange() {
        let display = screen()
        // A prompt may precede the first host frame, or outlive a hidden
        // host. Use the current display, keeping only live reservations.
        let host = hostScreen == display ? layout : nil
        guard host != nil || !entries.isEmpty || !translationFrames.isEmpty || lumiFrame != nil else {
            if !subtitleObstacles.isEmpty { subtitleObstacles = [] }
            publish(nil, EdgeFeedback())
            return
        }
        var layout = host ?? EdgePopupLayout(anchor: display.edge)
        let area = display.visibleFrame
        if let lumiFrame { layout.occupied.append(lumiFrame) }
        var obstacles: [CGRect] = []
        if !translationFrames.isEmpty {
            obstacles = layout.occupied
            if let menu = layout.expandedBounds { obstacles.append(menu) }
            if layout.voice && !layout.expanded {
                let input = layout.anchor.inputLayout(in: area)
                obstacles.append(input.strip(width: input.maximumWidth))
            }
        }
        layout.occupied += translationFrames
        for request in Request.allCases {
            guard let entry = entries[request], let panel = entry.panel else { continue }
            let slot = layout.place(entry.reservedSize, in: area, kind: request.kind)
            let visible = CGRect(x: layout.anchor.opensRight ? slot.minX : slot.maxX - entry.size.width,
                                 y: slot.minY + ((slot.height - entry.size.height) / 2).rounded(),
                                 width: entry.size.width, height: entry.size.height)
            let frame = visible.insetBy(dx: -entry.padding, dy: -entry.padding)
            if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
            // AppKit may snap a fractional slot to the window's backing grid.
            // The next panel must avoid the actual surface, excluding shadows.
            let surface = panel.frame.insetBy(dx: entry.padding, dy: entry.padding)
            layout.occupied.append(surface)
            if !translationFrames.isEmpty { obstacles.append(surface) }
        }
        if subtitleObstacles != obstacles { subtitleObstacles = obstacles }
        publish(layout, host == nil ? EdgeFeedback() : feedback)
    }
}
