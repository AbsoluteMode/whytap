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

    var headingWidth: CGFloat {
        switch self {
        case .enable: return 143
        case .detected: return 110
        case .reconnect:
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            let width = ((gapLabel ?? "") as NSString).size(withAttributes: [.font: font]).width
            return 110 + 8 + ceil(width)
        }
    }

    var size: CGSize {
        // Outer insets, title-to-actions gap, primary, Skip and button gaps.
        let actions: CGFloat = gapLabel == nil ? 92 + 4 + 44 : 53 + 4 + 91 + 4 + 44
        return CGSize(width: 17 + headingWidth + 15 + actions + 8, height: 52)
    }

    func size(fitting availableWidth: CGFloat) -> CGSize {
        guard size.width > availableWidth else { return size }
        // Keep all three actions at their original size on a narrow display.
        return CGSize(width: max(236, headingWidth + 32), height: 92)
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
    let reduced: Bool
    let onAction: (MeetingNudgeAction) -> Void

    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var entered = false
    @State private var leaving = false

    var body: some View {
        let gap = ribbon.gapLabel
        let size = ribbon.size(fitting: maximumWidth)
        let stacked = size.height > ribbon.size.height
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 15))
        layout {
            VStack(alignment: .leading, spacing: 3) {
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
            .frame(width: stacked ? size.width - 32 : ribbon.headingWidth, alignment: .leading)

            HStack(spacing: 4) {
                if gap != nil {
                    choice(.takeNotes, "Notes", width: 53)
                        .accessibilityHint("Start a new recording")
                    choice(.reconnect, "Reconnect", width: 91, primary: true)
                        .accessibilityHint("Resume the previous recording")
                } else {
                    choice(.takeNotes, "Take notes", width: stacked ? size.width - 80 : 92, primary: true)
                }
                choice(.skip, "Skip", width: 44)
            }
        }
        .padding(.leading, stacked ? 0 : 17)
        .padding(.trailing, stacked ? 0 : 8)
        .frame(width: size.width, height: size.height)
        .background {
            let shape = RoundedRectangle(cornerRadius: 23, style: .circular)
            shape.fill(LinearGradient(colors: [
                Color(red: 0.153, green: 0.169, blue: 0.212).opacity(opaque ? 1 : 0.97),
                Color(red: 0.078, green: 0.082, blue: 0.11).opacity(opaque ? 1 : 0.98)
            ], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(shape.strokeBorder(.white.opacity(0.15), lineWidth: 0.75))
        }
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

    private func choice(_ action: MeetingNudgeAction, _ label: String,
                        width: CGFloat, primary: Bool = false) -> some View {
        Button { choose(action) } label: {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .frame(width: width, height: primary ? 34 : 32)
        }
        .buttonStyle(EdgeRibbonChoice(primary: primary))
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

private struct EdgeRibbonChoice: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .circular)
        let down = enabled && configuration.isPressed
        let over = enabled && hovered
        let light = Color(red: 0.95, green: 0.945, blue: 0.99)
        let hover = Color(red: 0.84, green: 0.855, blue: 1)
        configuration.label
            .foregroundStyle(primary ? Color(white: 0.10) : .white)
            .background(primary ? (down ? Color(white: 0.75) : over ? hover : light)
                                : .white.opacity(down ? 0.24 : over ? 0.11 : 0), in: shape)
            .overlay {
                if enabled && focused {
                    shape.inset(by: 3).stroke(primary ? Color.blue : Color.cyan, lineWidth: 2)
                }
            }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.42)
            .focusEffectDisabled()
            .animation(reduced || down ? nil : .easeOut(duration: 0.12), value: over)
            .onHover { hovered = $0 }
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
