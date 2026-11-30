import SwiftUI

/// Right-band slot for an audio file dropped on the island: the drop hint
/// while a file hovers, a spinner while it becomes a meeting, then a check
/// mark (or a failure mark) for a few seconds. Driven by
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
        case .dropTarget: return "Drop"
        case .working(let remaining): return remaining > 1 ? "Notes \(remaining)" : "Notes"
        case .ready: return "Ready"
        case .failed: return "Failed"
        case .refused: return "No audio"
        }
    }

    /// `nil` while working: the spinner takes the icon's place.
    var systemImage: String? {
        switch status {
        case .dropTarget: return "arrow.down.circle.fill"
        case .working: return nil
        case .ready: return "checkmark.circle.fill"
        case .failed, .refused: return "exclamationmark.circle.fill"
        }
    }

    var accessibilityLabelText: String {
        switch status {
        case .dropTarget: return "Drop the audio file to make meeting notes"
        case .working(let remaining):
            return remaining > 1 ? "Making meeting notes from \(remaining) audio files"
                : "Making meeting notes from the audio file"
        case .ready: return "Meeting notes from the audio file are ready"
        case .failed: return "The meeting from the audio file failed. Open it to see why"
        case .refused: return "The file has no audio Whytap can read"
        }
    }

    /// The meeting a click opens; a click on a result without one only dismisses it.
    var meetingToOpen: UUID? {
        switch status {
        case .ready(let id), .failed(let id): return id
        case .dropTarget, .working, .refused: return nil
        }
    }

    var isResult: Bool {
        switch status {
        case .ready, .failed, .refused: return true
        case .dropTarget, .working: return false
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            } else {
                IslandUpdateSpinner()
                    .frame(width: 16, height: 16)
            }
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .fixedSize()
        }
        .contentShape(Capsule())
        .onTapGesture {
            if isResult { onOpen(meetingToOpen) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityAddTraits(isResult ? .isButton : [])
    }
}
