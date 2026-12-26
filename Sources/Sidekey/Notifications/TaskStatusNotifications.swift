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
    private var pending: [LocalNotificationEvent] = []
    private var recording = false

    init(defaults: UserDefaults, hub: LocalNotificationHub) {
        self.defaults = defaults
        self.hub = hub
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        clearing = hub.clearPresentations.sink { [weak self] source in
            guard source == nil || source == Self.sourceID else { return }
            self?.queue?.clear()
            self?.pending.removeAll()
        }
    }

    func reloadFromDefaults() {
        let saved = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        if saved != enabled { enabled = saved }
    }

    func record(_ changes: [TodoCompactNotice], for queue: TodoCompactNotices) {
        guard enabled, !changes.isEmpty else { return }
        self.queue = queue
        pending.append(contentsOf: changes.map { notice in
            LocalNotificationEvent(id: Self.sourceID + ":" + UUID().uuidString,
                source: Self.sourceID, sourceName: "Tasks", title: notice.title,
                body: "\(notice.previousLabel) → \(notice.currentLabel)", link: nil, timestamp: Date(),
                customTint: Self.tint, customLogo: Self.logo)
        })
        // One writer preserves order across rapid saves. Clear can also drop
        // queued writes so a cleared event never reappears in history.
        guard !recording else { return }
        recording = true
        Task {
            while !pending.isEmpty {
                await hub.receive(pending.removeFirst(), presentation: .taskWidget)
            }
            recording = false
        }
    }
}
