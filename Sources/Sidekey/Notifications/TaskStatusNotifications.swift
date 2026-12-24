import Combine
import Foundation

// WHY: .project-docs/decisions/2026-12-24-compact-tasks.md
/// The collapsed widget owns presentation. Notify owns the local history and
/// sound. A repeated transition after a real status change is a new arrival.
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
            if !enabled { queue?.clear() }
        }
    }

    private let defaults: UserDefaults
    private let hub: LocalNotificationHub
    private weak var queue: TodoCompactNotices?
    private var clearing: AnyCancellable?
    private var recording: Task<Void, Never>?

    init(defaults: UserDefaults, hub: LocalNotificationHub) {
        self.defaults = defaults
        self.hub = hub
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        clearing = hub.clearPresentations.sink { [weak self] source in
            if source == nil || source == Self.sourceID { self?.queue?.clear() }
        }
    }

    func reloadFromDefaults() {
        let saved = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        if saved != enabled { enabled = saved }
    }

    func record(_ changes: [TodoCompactNotice], for queue: TodoCompactNotices) {
        guard enabled, !changes.isEmpty else { return }
        self.queue = queue
        let events = changes.map { notice in
            LocalNotificationEvent(id: Self.sourceID + ":" + UUID().uuidString,
                source: Self.sourceID, sourceName: "Tasks", title: notice.title,
                body: "\(notice.previousLabel) → \(notice.currentLabel)", link: nil, timestamp: Date(),
                customTint: Self.tint, customLogo: Self.logo)
        }
        // Record each accepted change in order, even while a previous card
        // is still visible. Never replay history on expansion.
        recording = Task { [previous = recording, hub] in
            await previous?.value
            for event in events { await hub.receive(event, presentation: .taskWidget) }
        }
    }
}
