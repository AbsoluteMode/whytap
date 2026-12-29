import SwiftUI

/// The same measurement drives SwiftUI, the nonactivating panel and its
/// reserved rectangle in EdgePopupCoordinator. Ticking never changes it.
@MainActor
enum EdgeMeetingRibbon {
    case detected
    case enable
    case reconnect(TimeInterval)

    var title: String {
        if case .enable = self { return "Enable Meeting Notes?" }
        return "Meeting detected"
    }

    var gapLabel: String? {
        guard case .reconnect(let gap) = self else { return nil }
        let total = max(0, Int(gap.rounded()))
        let minutes = total / 60
        let remainder = total % 60
        return minutes > 0 ? "after \(minutes)m \(remainder)s" : "after \(remainder)s"
    }

    static let headingHeight: CGFloat = 40
    static let spacing: CGFloat = 8
    static let buttonHeight: CGFloat = 36
    static let notesWidth: CGFloat = 60
    static let skipWidth: CGFloat = 56

    private var width: CGFloat {
        switch self {
        case .detected: return 164
        case .enable: return 176
        case .reconnect: return 236
        }
    }

    var size: CGSize { size(fitting: .infinity) }

    func size(fitting availableWidth: CGFloat) -> CGSize {
        CGSize(width: max(0, min(width, availableWidth)),
               height: Self.headingHeight + Self.spacing + Self.buttonHeight)
    }

    // AppKit measures from the bottom of this borderless panel. Only use
    // these bounds for hover. SwiftUI buttons still own every click.
    func hover(at point: CGPoint, width: CGFloat) -> MeetingNudgeAction? {
        guard (0..<Self.buttonHeight).contains(point.y), point.x >= 0, point.x < width else { return nil }
        let skip = width - Self.skipWidth
        if point.x >= skip { return .skip }
        guard point.x < skip - Self.spacing else { return nil }
        if case .reconnect = self {
            if point.x < Self.notesWidth { return .takeNotes }
            return point.x >= Self.notesWidth + Self.spacing ? .reconnect : nil
        }
        return .takeNotes
    }
}

/// Only the existing Edge light announces the meeting. The deadline and
/// recording actions remain owned by the current suggestion.
// WHY: docs/decisions/2026-12-24-edge-panel-motion.md
struct EdgeMeetingPrompt: View {
    let side: IslandPosition
    /// The inline sample has no countdown. It must never take keyboard
    /// focus away from Continue or dispatch an actual meeting action.
    let deadline: Date?
    var ribbon: EdgeMeetingRibbon = .detected
    var maximumWidth: CGFloat = .infinity
    var hovered: MeetingNudgeAction?
    let reduced: Bool
    let onAction: (MeetingNudgeAction) -> Void

    @State private var entered = false
    @State private var leaving = false

    var body: some View {
        let gap = ribbon.gapLabel
        let size = ribbon.size(fitting: maximumWidth)
        VStack(spacing: EdgeMeetingRibbon.spacing) {
            VStack(spacing: 3) {
                HStack(spacing: 8) {
                    Text(ribbon.title)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.14)
                    if let gap {
                        Text(gap)
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.95)
                .frame(height: 16)
                if let deadline {
                    EdgeMeetingCountdown(deadline: deadline, side: side, reduced: reduced)
                } else {
                    Text("Sample call")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(height: 13)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: EdgeMeetingRibbon.headingHeight)
            .confirmationSurface(radius: EdgeMeetingRibbon.headingHeight / 2)

            HStack(spacing: EdgeMeetingRibbon.spacing) {
                if gap != nil {
                    choice(.takeNotes, "Notes", width: EdgeMeetingRibbon.notesWidth)
                        .accessibilityHint("Start a new recording")
                    choice(.reconnect, "Reconnect")
                        .accessibilityHint("Resume the previous recording")
                } else {
                    choice(.takeNotes, "Take notes")
                }
                choice(.skip, "Skip", width: EdgeMeetingRibbon.skipWidth)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityElement(children: .contain)
        .background {
            if deadline != nil {
                MeetingNudgeKeyHandler { key in
                    switch key {
                    case .return: choose(gap == nil ? .takeNotes : .reconnect)
                    case .escape: choose(.skip)
                    }
                }
            }
        }
        .modifier(EdgeSurfacePhase(side: side, progress: reduced || (entered && !leaving) ? 1 : 0))
        .allowsHitTesting(!leaving)
        .onAppear { withAnimation(reduced ? nil : EdgeSurfacePhase.arrival) { entered = true } }
        .task(id: deadline) {
            guard let deadline else { return }
            // Moving to a different display must not buy another 20 seconds.
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled else { return }
            choose(.timedOut)
        }
    }

    private func choice(_ action: MeetingNudgeAction, _ label: String, width: CGFloat? = nil) -> some View {
        Button { choose(action) } label: {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(width: width, height: EdgeMeetingRibbon.buttonHeight)
        }
        .buttonStyle(ConfirmationButtonStyle(radius: EdgeMeetingRibbon.buttonHeight / 2,
                                             pointerInside: deadline == nil ? nil : hovered == action))
    }

    private func choose(_ action: MeetingNudgeAction) {
        guard !leaving else { return }
        withAnimation(reduced ? nil : EdgeSurfacePhase.departure) { leaving = true }
        if reduced {
            onAction(action)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { onAction(action) }
        }
    }
}

private struct EdgeMeetingCountdown: View {
    let deadline: Date
    let side: IslandPosition
    let reduced: Bool

    var body: some View {
        let duration = MeetingsConfig.pillDecisionTimeoutSeconds
        TimelineView(.periodic(from: deadline.addingTimeInterval(-duration), by: 1)) { context in
            let remaining = IslandMeetingCountdown.remainingSeconds(now: context.date, deadline: deadline)
            let progress = IslandMeetingCountdown.progress(now: context.date, deadline: deadline, duration: duration)
            HStack(spacing: 6) {
                Capsule()
                    .fill(.white.opacity(0.14))
                    .overlay {
                        Capsule()
                            .fill(LinearGradient(colors: [Color(red: 0.58, green: 0.85, blue: 1),
                                                          Color(red: 0.77, green: 0.71, blue: 1)],
                                                 startPoint: .leading, endPoint: .trailing))
                            .scaleEffect(x: progress, y: 1, anchor: side == .left ? .leading : .trailing)
                            .animation(reduced ? nil : .easeOut(duration: 0.26), value: progress)
                    }
                    .frame(height: 2.5)
                Text("\(remaining)s")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.83))
                    .lineLimit(1)
                    .frame(width: 24, alignment: .trailing)
            }
            .frame(height: 13)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Meeting suggestion expires in \(remaining) seconds")
        }
    }
}
