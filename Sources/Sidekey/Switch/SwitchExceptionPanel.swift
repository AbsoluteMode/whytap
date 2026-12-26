import AppKit
import Combine
import SwiftUI

/// The question Switch asks under the island after the same replacement was
/// taken back twice, in the look of the Case prompt: "Stop replacing X with
/// Y?" with Option-Y and Option-N. It never takes keyboard focus, leaves by
/// itself after a few seconds, and nothing is saved without a Yes.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
struct SwitchExceptionView: View {
    let suggestion: SwitchSuggestion
    let width: CGFloat
    /// How long the question waits for an answer; the bar under the buttons runs out with it.
    var seconds: TimeInterval = LayoutSwitchController.questionSeconds
    let onAnswer: (Bool) -> Void
    /// The pointer came over the card or left it: the wait pauses and restarts.
    var onHold: (Bool) -> Void = { _ in }

    @State private var remaining: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func title(_ suggestion: SwitchSuggestion) -> String {
        "Stop replacing “\(suggestion.typed)” with “\(suggestion.converted)”?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: AppFeature.layoutSwitch.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                Text("Type Helper")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white)
                Text("you took this back twice")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 16)
            HStack(spacing: 6) {
                word(suggestion.typed)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.5))
                word(suggestion.converted)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                SwitchExceptionButton(title: "Keep replacing", keys: ["\u{2325}", "N"], prominent: false) { onAnswer(false) }
                SwitchExceptionButton(title: "Stop replacing", keys: ["\u{2325}", "Y"], prominent: true) { onAnswer(true) }
            }
            // The time left before the question leaves as "not now".
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Capsule().fill(Color.white.opacity(0.45)).frame(width: proxy.size.width * remaining)
                }
            }
            .frame(height: 2)
            .accessibilityHidden(true)
        }
        .onAppear(perform: run)
        .onHover { hovering in
            onHold(hovering)
            if hovering {
                withAnimation(nil) { remaining = 1 }
            } else {
                run()
            }
        }
        .switchExceptionCard(width: width)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.title(suggestion))
    }

    private func run() {
        remaining = 1
        withAnimation(reduceMotion ? nil : .linear(duration: seconds)) { remaining = reduceMotion ? 1 : 0 }
    }

    private func word(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.9))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.08)))
    }
}

/// "X stays as typed" with Undo, for a moment after a Yes.
struct SwitchExceptionSavedView: View {
    let suggestion: SwitchSuggestion
    let width: CGFloat
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.green.opacity(0.9))
            Text("“\(suggestion.typed)” stays as typed")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button("Undo", action: onUndo)
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(CaseApprovalView.accent)
        }
        .switchExceptionCard(width: width)
    }
}

private struct SwitchCardSurface: View {
    @Environment(\.islandEdgeStyle) private var edge
    var body: some View {
        let radius = CaseApprovalView.bottomCornerRadius
        UnevenRoundedRectangle(topLeadingRadius: edge ? radius : 0, bottomLeadingRadius: radius,
                               bottomTrailingRadius: radius, topTrailingRadius: edge ? radius : 0,
                               style: .continuous)
            .fill(Color.black)
    }
}

private extension View {
    /// The Case prompt's surface: black, attached to the island, round at the bottom.
    func switchExceptionCard(width: CGFloat) -> some View {
        padding(.horizontal, 12)
            .padding(.top, 8 + CaseApprovalView.islandSeam)
            .padding(.bottom, 12)
            .frame(width: width, alignment: .leading)
            .background(alignment: .top) {
                SwitchCardSurface()
            }
            .environment(\.colorScheme, .dark)
    }
}

private struct SwitchExceptionButton: View {
    let title: String
    let keys: [String]
    let prominent: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                HotkeyHintView(keys: keys, style: .keycaps, size: .compact)
            }
            .foregroundStyle(Color.white.opacity(prominent ? 1 : 0.88))
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(Capsule().fill(prominent
                ? CaseApprovalView.accent.opacity(hovering ? 1 : 0.9)
                : Color.white.opacity(hovering ? 0.18 : 0.11)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}

/// Borderless non-activating panel under the island, where the Case prompt
/// goes; the two never show together (Switch does not ask over a Case prompt).
@MainActor
final class SwitchExceptionPanel: NSPanel {
    private let controller: LayoutSwitchController
    private let host: SwitchExceptionHostingView
    private var cancellables = Set<AnyCancellable>()

    init(controller: LayoutSwitchController) {
        self.controller = controller
        host = SwitchExceptionHostingView(rootView: AnyView(EmptyView()))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 312, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle,
                              .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = host
        for event in [NSApplication.didChangeScreenParametersNotification,
                      IslandScreenResolver.selectionDidChangeNotification] {
            NotificationCenter.default.publisher(for: event)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.isVisible else { return }
                    self.position()
                }
                .store(in: &cancellables)
        }
        AppState.shared.$casePin.map { $0 != nil }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isVisible else { return }
                self.show(suggestion: self.controller.suggestion, confirmed: self.controller.confirmed)
            }
            .store(in: &cancellables)
        controller.$suggestion
            .combineLatest(controller.$confirmed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] suggestion, confirmed in self?.show(suggestion: suggestion, confirmed: confirmed) }
            .store(in: &cancellables)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private func show(suggestion: SwitchSuggestion?, confirmed: SwitchSuggestion?) {
        // The island comes out of idle-hide and squares its bottom first, so
        // the card hangs from it and never floats alone.
        AppState.shared.layoutSwitchCardAttached = suggestion != nil || confirmed != nil
        let islandFrame = IslandFrameLayout.islandFrame(on: IslandScreenResolver.currentDescriptor())
        if let suggestion {
            host.rootView = AnyView(SwitchExceptionView(
                suggestion: suggestion, width: islandFrame.width,
                onAnswer: { [controller] in controller.answerSuggestion($0) },
                onHold: { [controller] in controller.holdQuestion($0) })
                // A new question is a new card: its bar starts full.
                .environment(\.islandEdgeStyle, EdgeFanPreferences.shared.edge != nil)
                .id(suggestion))
        } else if let confirmed {
            host.rootView = AnyView(SwitchExceptionSavedView(suggestion: confirmed, width: islandFrame.width) { [controller] in
                controller.undoConfirmed()
            }.environment(\.islandEdgeStyle, EdgeFanPreferences.shared.edge != nil))
        } else {
            EdgePopupCoordinator.shared.remove(self, for: .replacement)
            orderOut(nil)
            return
        }
        position()
        sharingType = PrivacyPreferences.shared.screenshotProtectionEnabled ? .none : .readOnly
        orderFrontRegardless()
    }

    private func position() {
        let islandFrame = IslandFrameLayout.islandFrame(on: IslandScreenResolver.currentDescriptor())
        let height = ceil(host.fittingSize.height)
        let anchor = IslandCasePin.anchor(below: islandFrame, pinned: AppState.shared.casePin != nil)
        let target = CaseApprovalPanel.frame(islandFrame: anchor, cardHeight: max(height, 1),
                                             meetingNudgeVisible: AppState.shared.meetingSuggestionActive,
                                             agentAnswerHeight: AppState.shared.agentAnswerCardHeight)
        EdgePopupCoordinator.shared.position(self, for: .replacement, fallback: target)
        host.frame = NSRect(origin: .zero, size: target.size)
    }
}

/// Buttons work on the first click without taking keyboard focus.
private final class SwitchExceptionHostingView: NSHostingView<AnyView> {
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
