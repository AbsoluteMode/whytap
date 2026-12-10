import AppKit
import Foundation

/// Which Case key shows "copied" right now. The copy button of that key
/// turns into a checkmark for `shownFor`, then goes back; copying another
/// key moves the checkmark there. Holds only the key's ID, never its value.
// WHY: docs/DESIGN.md — Case copy confirmation, 2026-12-10.
@MainActor
final class CaseCopyFeedback: ObservableObject {
    /// How long the checkmark stays, the same as History's "Copied" toast.
    static let shownFor: TimeInterval = 1.5

    typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void

    @Published private(set) var copiedSecretID: UUID?

    private let schedule: Scheduler
    private let announce: () -> Void
    private var generation: UInt64 = 0

    init(
        schedule: @escaping Scheduler = CaseCopyFeedback.defaultSchedule,
        announce: @escaping () -> Void = CaseCopyFeedback.announceToVoiceOver
    ) {
        self.schedule = schedule
        self.announce = announce
    }

    /// Call after a key's value reached the clipboard.
    func copied(_ secretID: UUID) {
        copiedSecretID = secretID
        generation &+= 1
        let token = generation
        announce()
        schedule(Self.shownFor) { [weak self] in
            // A newer copy owns the checkmark now; this older timer is stale.
            guard let self, self.generation == token else { return }
            self.copiedSecretID = nil
        }
    }

    nonisolated private static func defaultSchedule(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
    }

    /// VoiceOver does not see an icon change, so it is told in words.
    nonisolated private static func announceToVoiceOver() {
        DispatchQueue.main.async {
            NSAccessibility.post(
                element: NSApplication.shared,
                notification: .announcementRequested,
                userInfo: [.announcement: "Copied",
                           .priority: NSAccessibilityPriorityLevel.medium.rawValue]
            )
        }
    }
}
