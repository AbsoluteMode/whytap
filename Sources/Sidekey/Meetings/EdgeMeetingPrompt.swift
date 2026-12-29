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
        case .enable: return 196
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
            heading
                .background { glassTint(height: EdgeMeetingRibbon.headingHeight) }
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

    @ViewBuilder
    private var heading: some View {
        let title = Text(ribbon.title)
            .font(.system(size: 13, weight: .semibold))
            .tracking(-0.14)
        if let deadline {
            let duration = MeetingsConfig.pillDecisionTimeoutSeconds
            TimelineView(.periodic(from: deadline.addingTimeInterval(-duration), by: 1)) { context in
                let seconds = IslandMeetingCountdown.remainingSeconds(now: context.date, deadline: deadline)
                HStack(spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        title
                        if let gap = ribbon.gapLabel {
                            Text(gap)
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.95)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    countdown(seconds)
                }
                .padding(.leading, 12)
                .padding(.trailing, 5)
                .frame(height: EdgeMeetingRibbon.headingHeight)
                .background {
                    let progress = IslandMeetingCountdown.progress(now: context.date, deadline: deadline, duration: duration)
                    let animateUntil = reduced ? nil : deadline
                    EdgeMeetingFill(side: side, progress: progress, animateUntil: animateUntil)
                        .id(animateUntil)
                }
            }
        } else {
            VStack(spacing: 3) {
                title.frame(height: 16)
                Text("Sample call")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(height: 13)
            }
            .frame(maxWidth: .infinity)
            .frame(height: EdgeMeetingRibbon.headingHeight)
        }
    }

    // Keep the labels readable over bright windows, including the part
    // exposed as the fill drains. Leave the glass rim clear.
    @ViewBuilder
    private func glassTint(height: CGFloat) -> some View {
        if deadline != nil {
            RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                .inset(by: 0.6)
                .fill(Color(red: 0.06, green: 0.08, blue: 0.14).opacity(0.49))
                .allowsHitTesting(false)
        }
    }

    private func countdown(_ seconds: Int) -> some View {
        Text("\(seconds)s")
            .font(.system(size: 11.25, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .frame(width: 30, height: 30)
            .background {
                Circle()
                    .fill(LinearGradient(colors: [.black.opacity(0.32), .black.opacity(0.12)],
                                         startPoint: .top, endPoint: .bottom))
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.06), .white.opacity(0.26)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.5)
            }
            .accessibilityLabel(seconds == 1 ? "Meeting suggestion expires in 1 second"
                                              : "Meeting suggestion expires in \(seconds) seconds")
    }

    private func choice(_ action: MeetingNudgeAction, _ label: String, width: CGFloat? = nil) -> some View {
        Button { choose(action) } label: {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(width: width, height: EdgeMeetingRibbon.buttonHeight)
                .background { glassTint(height: EdgeMeetingRibbon.buttonHeight) }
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

/// Slide a full-size tint under the label. Its moving end stays round even
/// in the last second. Only the number needs a tick while the tint drains.
private struct EdgeMeetingFill: View {
    let side: IslandPosition
    let progress: Double
    let animateUntil: Date?
    @State private var draining = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: EdgeMeetingRibbon.headingHeight / 2, style: .continuous)
        GeometryReader { proxy in
            shape
                .fill(LinearGradient(colors: [Color(red: 0.095, green: 0.49, blue: 0.95).opacity(0.43),
                                              Color(red: 0.46, green: 0.38, blue: 0.96).opacity(0.5)],
                                     startPoint: .top, endPoint: .bottomTrailing))
                .offset(x: proxy.size.width * ((draining ? 0 : progress) - 1))
        }
        .scaleEffect(x: side == .left ? 1 : -1, y: 1)
        .clipShape(shape.inset(by: 0.6))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard let animateUntil else { return }
            withAnimation(.linear(duration: max(0, animateUntil.timeIntervalSinceNow))) { draining = true }
        }
    }
}
