import SwiftUI

/// Right-band slot for a file put in the island's drop area: a check mark (or
/// a failure mark) for a few seconds once it became a meeting. Nothing shows
/// while it is in work. Driven by
/// `AppState.meetingImportStatus`.
///
/// Same shape as `IslandJustUpdatedPill`: an icon and one short word in the
/// 70 pt band, the detail in the accessibility label, and `.onTapGesture`
/// instead of `Button` (the island is a non-key, nonactivating panel).
// WHY: .project-docs/decisions/2026-11-30-meeting-from-audio-file.md
struct IslandMeetingImportPill: View {
    let status: MeetingImportIslandStatus
    /// A click on a result: dismisses it and, with an id, opens that meeting.
    let onOpen: (UUID?) -> Void

    // MARK: - Testable computed properties

    var label: String {
        switch status {
        case .ready: return "Ready"
        case .failed: return "Failed"
        case .refused(let reason):
            switch reason {
            case .noAudio: return "No audio"
            case .notAudio, .unreadable: return "Can't read"
            case .tooLong: return "Too long"
            case .unavailable: return "Notes off"
            }
        }
    }

    var systemImage: String {
        switch status {
        case .ready: return "checkmark.circle.fill"
        case .failed, .refused: return "exclamationmark.circle.fill"
        }
    }

    var accessibilityLabelText: String {
        switch status {
        case .ready: return "The meeting from the recording is ready"
        case .failed: return "The meeting from the recording failed. Open it to see why"
        case .refused(let reason):
            switch reason {
            case .noAudio: return "The file has no sound, so no meeting was made"
            case .notAudio, .unreadable: return "Whytap cannot read this file, so no meeting was made"
            case .tooLong: return "The file is too long for one meeting"
            case .unavailable: return "Meeting Notes cannot take files right now"
            }
        }
    }

    /// The meeting a click opens; a click on a result without one only dismisses it.
    var meetingToOpen: UUID? {
        switch status {
        case .ready(let id), .failed(let id): return id
        case .refused: return nil
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
        }
        .contentShape(Capsule())
        .onTapGesture { onOpen(meetingToOpen) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityAddTraits(.isButton)
    }
}
