import AppKit

/// Geometry only. The meeting, Switch and Case controllers continue to own
/// their deadlines, keyboard handling and decisions. No prompt is completed,
/// rebuilt or made key when a different popup appears.
@MainActor
final class EdgePopupCoordinator {
    static let shared = EdgePopupCoordinator()
    enum Request: CaseIterable {
        case approval, meeting, replacement, fileDrop, caseHistory, inputBlocker, copied

        var kind: EdgePopupLayout.Kind {
            switch self {
            case .approval, .meeting, .replacement: .request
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
    private(set) var translationFrames: [CGRect] = []
    var onTranslationChange: (() -> Void)?
    var commandFrames: [CGRect] {
        guard let layout else { return [] }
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
        self.layout = layout
        self.feedback = feedback
        arrange()
    }

    /// Only the painted surface occupies space. Shadow margins stay transparent
    /// and a hover label grows from the same icon even beside a large command.
    func position(_ panel: NSPanel, for request: Request, fallback: NSRect,
                  padding: CGFloat = 0, expandedSize: CGSize? = nil) {
        let display = screen()
        guard let edge = display.edge else {
            remove(panel, for: request)
            panel.setFrame(fallback, display: true, animate: false)
            return
        }
        let size = fallback.insetBy(dx: padding, dy: padding).size
        entries[request] = Entry(panel: panel, size: size, reservedSize: expandedSize ?? size, padding: padding)
        arrange(fallback: EdgePopupLayout(anchor: edge))
    }

    func remove(_ panel: NSPanel, for request: Request) {
        guard entries[request]?.panel === panel else { return }
        entries[request] = nil
        arrange()
    }

    private func arrange(fallback: EdgePopupLayout? = nil) {
        guard var layout = layout ?? fallback else {
            publish(nil, EdgeFeedback())
            return
        }
        let area = screen().visibleFrame
        layout.occupied += translationFrames
        for request in Request.allCases {
            guard let entry = entries[request], let panel = entry.panel else { continue }
            let slot = layout.place(entry.reservedSize, in: area, kind: request.kind)
            let visible = CGRect(x: layout.anchor.opensRight ? slot.minX : slot.maxX - entry.size.width,
                                 y: slot.minY + ((slot.height - entry.size.height) / 2).rounded(),
                                 width: entry.size.width, height: entry.size.height)
            layout.occupied.append(visible)
            let frame = visible.insetBy(dx: -entry.padding, dy: -entry.padding)
            if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
        }
        if self.layout != nil { publish(layout, feedback) }
    }
}
