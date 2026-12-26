import Combine
import Foundation

/// App-owned source: no script, provider setup or system notification permission.
// WHY: .project-docs/decisions/2026-10-20-meeting-ready-notifications.md
@MainActor
final class MeetingReadyNotifications: ObservableObject {
    static let shared = MeetingReadyNotifications(defaults: .standard, hub: .shared)
    nonisolated static let sourceID = "builtin.meeting-ready"
    nonisolated private static let transcriptTitle = "Meeting transcript is ready"
    private static let enabledKey = "notifications.meetingReady.enabled"

    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.enabledKey) }
    }
    private let defaults: UserDefaults
    private let hub: LocalNotificationHub

    init(defaults: UserDefaults, hub: LocalNotificationHub) {
        self.defaults = defaults
        self.hub = hub
        // Absence means ON for both existing installations and new users.
        // Never overwrite a user's explicit OFF when the app starts again.
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    private static func bannerBody(for event: MeetingsCoordinatorEvent) -> String? {
        guard case .meetingTranscriptAvailable = event else { return nil }
        return "Open transcript. No notes model."
    }

    @discardableResult
    func receive(_ event: MeetingsCoordinatorEvent) async -> Bool {
        guard enabled else { return false }
        let id: UUID
        let stage: String
        let title: String
        let body: String
        switch event {
        case .newMeetingAvailable(let meetingId):
            stage = "notes"
            (id, title, body) = (meetingId, "Meeting notes are ready", "Click to open your meeting notes.")
        case .meetingTranscriptAvailable(let meetingId):
            // WHY: .project-docs/decisions/2026-11-28-meeting-transcript-without-notes-model.md
            stage = "transcript"
            (id, title, body) = (meetingId, Self.transcriptTitle,
                                 "No notes model is chosen. Click to open the transcript.")
        case .meetingFailed:
            return false
        }
        return await hub.receive(LocalNotificationEvent(
            id: Self.sourceID + ":" + id.uuidString + ":" + stage,
            source: Self.sourceID, sourceName: "Meeting notes",
            title: title, body: body,
            link: nil, timestamp: Date(), customTint: "#785EFF", customLogo: "whytap",
            meetingID: id, compactBody: Self.bannerBody(for: event)
        ))
    }

    /// Older archives used the same ID for both stages. The old fixed
    /// title disambiguates those entries without rewriting the user's file.
    nonisolated static func deduplicationID(_ event: LocalNotificationEvent) -> String {
        guard event.source == sourceID, let id = event.meetingID,
              event.id == sourceID + ":" + id.uuidString else { return event.id }
        return event.id + (event.title == transcriptTitle ? ":transcript" : ":notes")
    }
}
