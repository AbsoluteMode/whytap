import SwiftUI

/// The host is nonactivating. Keep the two (or three) choices at fixed
/// coordinates, including when a pointer crosses from one to the next.
// WHY: docs/decisions/2026-12-24-edge-panel-motion.md
struct EdgeMeetingPrompt: View {
    static func size(on side: IslandPosition) -> CGSize {
        side.horizontal ? CGSize(width: 452, height: 52) : CGSize(width: 310, height: 86)
    }
    let side: IslandPosition
    let deadline: Date
    var gap: TimeInterval?
    var enabling = false
    let reduced: Bool
    let onAction: (MeetingNudgeAction) -> Void

    @State private var entered = false
    @State private var leaving = false

    var body: some View {
        let size = Self.size(on: side)
        let row = side.horizontal ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
        row {
            HStack(spacing: 8) {
                EdgeMeetingSignal(reverse: side == .right, reduced: reduced)
                title
                Spacer(minLength: 0)
                EdgeMeetingCountdown(deadline: deadline, reduced: reduced)
            }
            .padding(.horizontal, side.horizontal ? 2 : 4)
            .frame(height: side.horizontal ? 32 : 24)

            HStack(spacing: 6) {
                if gap != nil {
                    choice(.takeNotes, "Notes")
                        .accessibilityHint("Start a new recording")
                    choice(.reconnect, "Reconnect", icon: "arrow.triangle.2.circlepath", primary: true)
                        .frame(width: side.horizontal ? 108 : 122)
                        .accessibilityHint("Resume the previous recording")
                } else {
                    choice(.takeNotes, "Take notes", icon: "note.text", primary: true)
                }
                choice(.skip, "Skip")
                    .frame(width: side.horizontal ? 48 : (gap == nil ? 86 : 56))
            }
            .frame(width: side.horizontal ? (gap == nil ? 185 : 220) : nil)
        }
        .padding(10)
        .frame(width: size.width, height: size.height)
        .background { EdgePanelSurface(radius: 18) }
        .accessibilityElement(children: .contain)
        .background(MeetingNudgeKeyHandler { key in
            switch key {
            case .return: choose(gap == nil ? .takeNotes : .reconnect)
            case .escape: choose(.skip)
            }
        })
        .modifier(EdgeSurfacePhase(side: side, progress: reduced || (entered && !leaving) ? 1 : 0))
        .allowsHitTesting(!leaving)
        .onAppear { withAnimation(reduced ? nil : EdgeSurfacePhase.arrival) { entered = true } }
        .task(id: deadline) {
            // Moving to a different display must not buy another 20 seconds.
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled else { return }
            choose(.timedOut)
        }
    }

    private var title: some View {
        let layout = side.horizontal ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                     : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(enabling ? "Enable Meeting Notes?" : "Meeting detected")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            if let gap {
                Text(MeetingNudgeView.gapLabel(gap))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.74))
                    .monospacedDigit()
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func choice(_ action: MeetingNudgeAction, _ label: String,
                        icon: String? = nil, primary: Bool = false) -> some View {
        Button { choose(action) } label: {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 32)
        }
        .buttonStyle(EdgeChoiceStyle(primary: primary))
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

/// One sweep of light on detection. The bars settle into a static mark.
/// Only a genuine recording drives live levels.
private struct EdgeMeetingSignal: View {
    let reverse: Bool
    let reduced: Bool
    @State private var played = false

    var body: some View {
        SignalBars(progress: reduced || played ? 1 : 0, reverse: reverse)
            .frame(width: 24, height: 24)
            .accessibilityHidden(true)
            .onAppear { withAnimation(reduced ? nil : .linear(duration: 0.62)) { played = true } }
    }

    private struct SignalBars: View, Animatable {
        var progress: CGFloat
        let reverse: Bool
        var animatableData: CGFloat {
            get { progress }
            set { progress = newValue }
        }

        var body: some View {
            HStack(spacing: 1.7) {
                ForEach(0..<6) { index in
                    bar(index)
                }
            }
        }

        private func bar(_ index: Int) -> some View {
            let heights: [CGFloat] = [5, 11, 18, 9, 14, 6]
            let distance = CGFloat(reverse ? 5 - index : index)
            let t = min(1, max(0, (progress - 0.082 * distance) / 0.52))
            let pulse = pow(sin(.pi * t), 2)
            let tint = Color(red: 0.55 + Double(index) * 0.044, green: 0.87 - Double(index) * 0.031, blue: 1)
            return Capsule()
                .fill(tint)
                .frame(width: 2.4, height: 3 + (heights[index] - 3) * min(1, t * 2) + 5 * pulse)
                .brightness(0.34 * pulse)
                .shadow(color: tint.opacity(0.75 * pulse), radius: 3)
        }
    }
}

private struct EdgeMeetingCountdown: View {
    let deadline: Date
    let reduced: Bool

    var body: some View {
        let duration = MeetingsConfig.pillDecisionTimeoutSeconds
        TimelineView(.periodic(from: deadline.addingTimeInterval(-duration), by: 1)) { context in
            let remaining = IslandMeetingCountdown.remainingSeconds(now: context.date, deadline: deadline)
            let progress = IslandMeetingCountdown.progress(now: context.date, deadline: deadline, duration: duration)
            ZStack {
                Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1.6)
                Circle().inset(by: 0.8).trim(from: 0, to: progress)
                    .stroke(.white.opacity(0.86), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduced ? nil : .linear(duration: 0.26), value: progress)
                Text(String(remaining))
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .frame(width: 24, height: 24)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Meeting suggestion expires in \(remaining) seconds")
        }
    }
}
