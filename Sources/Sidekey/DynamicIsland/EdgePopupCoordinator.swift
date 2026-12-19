import AppKit

/// Geometry only. The meeting, Switch and Case controllers continue to own
/// their deadlines, keyboard handling and decisions. No prompt is completed,
/// rebuilt or made key when a different popup appears.
@MainActor
final class EdgePopupCoordinator {
    static let shared = EdgePopupCoordinator()
    enum Request: CaseIterable { case approval, meeting, replacement }

    private struct Entry {
        weak var panel: NSPanel?
        let size: CGSize
    }

    private var entries: [Request: Entry] = [:]
    private var layout: EdgePopupLayout?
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
        self.layout = layout
        self.feedback = feedback
        arrange()
    }

    func position(_ panel: NSPanel, for request: Request, fallback: NSRect) {
        let edge = screen().edge != nil
        if edge {
            panel.contentView?.layer?.cornerRadius = min(16, fallback.height / 2)
            panel.contentView?.layer?.masksToBounds = true
            entries[request] = Entry(panel: panel, size: fallback.size)
            arrange()
        } else {
            remove(panel, for: request)
        }
        if !edge || layout == nil {
            panel.setFrame(fallback, display: true, animate: false)
        }
    }

    func remove(_ panel: NSPanel, for request: Request) {
        guard entries[request]?.panel === panel else { return }
        entries[request] = nil
        panel.contentView?.layer?.cornerRadius = 0
        panel.contentView?.layer?.masksToBounds = false
        arrange()
    }

    private func arrange() {
        guard var layout else {
            publish(nil, EdgeFeedback())
            return
        }
        let area = screen().visibleFrame
        for request in Request.allCases {
            guard let entry = entries[request], let panel = entry.panel else { continue }
            let frame = layout.place(entry.size, in: area, kind: .request)
            layout.occupied.append(frame)
            if panel.frame != frame { panel.setFrame(frame, display: true, animate: false) }
        }
        publish(layout, feedback)
    }
}
