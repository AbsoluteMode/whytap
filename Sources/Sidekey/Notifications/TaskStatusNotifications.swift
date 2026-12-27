import Combine
import Foundation

// WHY: .project-docs/decisions/2026-12-24-compact-tasks.md
/// Only the live banner has a click action. The archive retains a single
/// transition even after the collapsed session has ended.
@MainActor
final class TaskStatusNotifications: ObservableObject {
    static let shared = TaskStatusNotifications(defaults: .standard, hub: .shared)
    nonisolated static let enabledKey = "notifications.tasks.enabled"
    static let sourceID = "builtin.tasks"
    static let logo = "checklist"
    static let tint = "#38AE94"

    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.enabledKey)
            if !enabled { endSession() }
        }
    }

    private let defaults: UserDefaults
    private let hub: LocalNotificationHub
    struct Banner {
        let event: LocalNotificationEvent
        let isCurrent: @MainActor () -> Bool
        let open: @MainActor () -> Void
    }

    private var session = UUID()
    private var visibleIDs: Set<UUID> = []
    private var clearing: AnyCancellable?
    private var pending: [(LocalNotificationEvent, Banner)] = []
    private var recording = false

    init(defaults: UserDefaults, hub: LocalNotificationHub) {
        self.defaults = defaults
        self.hub = hub
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        clearing = hub.clearPresentations.sink { [weak self] source in
            guard source == nil || source == Self.sourceID else { return }
            self?.endSession()
            self?.pending.removeAll()
        }
    }

    /// Older Tasks notifications stored the previous and current labels verbatim.
    /// Translate the pair for display only, without rewriting notification history.
    static func historyBody(_ event: LocalNotificationEvent) -> String {
        guard event.source == sourceID else { return event.body }
        let labels = event.body.components(separatedBy: " → ")
        guard labels.count == 2 else { return event.body }
        return labels.map(TodoCompactStatus.displayText).joined(separator: " → ")
    }

    func reloadFromDefaults() {
        let saved = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        if saved != enabled { enabled = saved }
    }

    func endSession() {
        session = UUID()
        visibleIDs.removeAll()
        hub.removeStaleTaskBanners()
    }

    func record(_ changes: [TodoCompactNotice], visible: TodoCompactSnapshot,
                open: @escaping @MainActor (TodoCompactStatus?) -> Void) {
        guard enabled else { return }
        visibleIDs = Set(visible.entries.keys)
        hub.removeStaleTaskBanners()
        for change in changes where visibleIDs.contains(change.taskID) {
            let event = LocalNotificationEvent(id: Self.sourceID + ":" + UUID().uuidString,
                source: Self.sourceID, sourceName: "Tasks", title: change.title,
                body: "\(change.previousLabel) → \(change.currentLabel)", link: nil, timestamp: Date(),
                customDuration: 3, customTint: Self.tint, customLogo: Self.logo)
            let group = TodoCompactStatus.classify(change.to)
            // Same identity, separate display text. A popup never receives
            // the archived previous label, even through accessibility.
            let live = LocalNotificationEvent(id: event.id, source: event.source, sourceName: event.sourceName,
                title: change.currentLabel, body: change.title.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                link: nil, timestamp: event.timestamp, customDuration: 3)
            let banner = Banner(event: live, isCurrent: { [weak self, session, id = change.taskID] in
                guard let self else { return false }
                return self.session == session && self.visibleIDs.contains(id)
            }, open: { open(group) })
            pending.append((event, banner))
        }
        // Serialize archive writes across rapid updates. Notify owns the
        // only presentation queue and its normal hover / dismissal timing.
        guard !recording, !pending.isEmpty else { return }
        recording = true
        Task {
            while !pending.isEmpty {
                let (event, banner) = pending.removeFirst()
                await hub.receive(event, taskBanner: banner)
            }
            recording = false
        }
    }
}
