import AppKit
import Combine
import SwiftUI

/// The question Switch asks under the island after the same replacement was
/// taken back twice, in the look of the Case prompt: "Stop replacing X with
/// Y?" with the shared decision shortcuts. It never takes keyboard focus, leaves by
/// itself after a few seconds, and nothing is saved without a Yes.
// WHY: .project-docs/decisions/2026-11-29-layout-switch.md
struct SwitchExceptionView: View {
    @ObservedObject private var hotkeys = HotkeyPreferences.shared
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
        VStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Image(systemName: AppFeature.layoutSwitch.symbol).accessibilityHidden(true)
                    Text("Stop replacing?").fontWeight(.semibold)
                    Spacer(minLength: 0)
                    Text("Type Helper").foregroundStyle(.white.opacity(0.72))
                }
                .font(.system(size: 12.5))
                HStack(spacing: 6) {
                    word(suggestion.typed)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.70))
                    word(suggestion.converted)
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.13))
                        Capsule().fill(Color.white.opacity(0.85)).frame(width: proxy.size.width * remaining)
                    }
                }.frame(height: 1.5).accessibilityHidden(true)
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .confirmationSurface()
            .help("You took this replacement back twice.")
            HStack(spacing: 7) {
                Button { onAnswer(false) } label: {
                    ConfirmationLabel(title: "Keep replacing", contents: hotkeys.confirmations.decline.contents)
                }
                Button { onAnswer(true) } label: {
                    ConfirmationLabel(title: "Stop replacing", contents: hotkeys.confirmations.accept.contents)
                }
            }
            .buttonStyle(ConfirmationButtonStyle())
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .onAppear(perform: run)
        .onHover { hovering in
            onHold(hovering)
            if hovering {
                withAnimation(nil) { remaining = 1 }
            } else {
                run()
            }
        }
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
            Button(action: onUndo) {
                Text("Undo")
                    .padding(.horizontal, 8)
                    .frame(height: 24)
            }
            .buttonStyle(ConfirmationButtonStyle())
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color(red: 0.52, green: 0.79, blue: 1))
        }
        .padding(8)
        .frame(width: width)
        .confirmationSurface()
    }
}

/// Switch owns its question and Saved/Undo lifetimes. A change to another
/// panel only repositions the currently presented Switch surface.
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
        PrivacyPreferences.shared.trackScreenshotProtection(of: self)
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
        for event in [IslandScreenCache.didRefreshNotification,
                      IslandScreenResolver.selectionDidChangeNotification] {
            NotificationCenter.default.publisher(for: event)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.isVisible else { return }
                    self.show(suggestion: self.controller.suggestion, confirmed: self.controller.confirmed)
                }
                .store(in: &cancellables)
        }
        // A longer binding can move the keycaps to a second line.
        // Remeasure the visible card without starting its deadline again.
        HotkeyPreferences.shared.$confirmations.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isVisible, let suggestion = self.controller.suggestion else { return }
                self.show(suggestion: suggestion, confirmed: nil)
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
        AppState.shared.layoutSwitchCardAttached = suggestion != nil || confirmed != nil
        let screen = IslandScreenResolver.currentDescriptor()
        let islandFrame = IslandFrameLayout.islandFrame(on: screen)
        if let suggestion {
            host.rootView = AnyView(SwitchExceptionView(
                suggestion: suggestion, width: islandFrame.width,
                onAnswer: { [controller] in controller.answerSuggestion($0) },
                onHold: { [controller] in controller.holdQuestion($0) })
                // A new question is a new card: its bar starts full.
                .modifier(EdgeSurfaceEntrance(side: screen.edge.side))
                .environment(\.islandEdgeStyle, true)
                .id(suggestion))
        } else if let confirmed {
            host.rootView = AnyView(SwitchExceptionSavedView(suggestion: confirmed, width: islandFrame.width) { [controller] in
                controller.undoConfirmed()
            }.modifier(EdgeSurfaceEntrance(side: screen.edge.side))
                .environment(\.islandEdgeStyle, true))
        } else {
            EdgePopupCoordinator.shared.remove(self, for: .replacement)
            orderOut(nil)
            host.rootView = AnyView(EmptyView())
            return
        }
        let size = CGSize(width: islandFrame.width, height: max(ceil(host.fittingSize.height), 1))
        EdgePopupCoordinator.shared.position(self, for: .replacement, size: size)
        host.frame = NSRect(origin: .zero, size: size)
        orderFrontRegardless()
    }
}

/// Buttons work on the first click without taking keyboard focus.
private final class SwitchExceptionHostingView: NSHostingView<AnyView> {
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
