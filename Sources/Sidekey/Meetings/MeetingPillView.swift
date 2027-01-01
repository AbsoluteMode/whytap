import AppKit
import Combine
import Foundation
import SwiftUI

extension MeetingPillState {
    var edgeRibbon: EdgeMeetingRibbon {
        switch self {
        case .suggestingReconnect(_, _, let gap, _): return .reconnect(gap)
        case .suggesting where !UserPreferencesCache.shared.currentMeetingsEnabled: return .enable
        default: return .detected
        }
    }
}

/// Only live decisions use this window. The recording controls are part of Edge.
struct MeetingPillView: View {
    @ObservedObject var controller: MeetingPillController
    var edgeSide: IslandPosition
    var edgeWidth: CGFloat = .infinity
    var hovered: MeetingNudgeAction?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        let state = controller.state
        switch state {
        case .hidden, .recording, .paused:
            Color.clear
        case .suggesting(let meetingId, let deadline), .suggestingReconnect(let meetingId, _, _, let deadline):
            EdgeMeetingPrompt(side: edgeSide, deadline: deadline,
                              ribbon: state.edgeRibbon, maximumWidth: edgeWidth, hovered: hovered, reduced: reduced) {
                handleNudgeAction($0, expected: state)
            }
            .id(meetingId)
        }
    }

    private func handleNudgeAction(_ action: MeetingNudgeAction, expected: MeetingPillState) {
        // A caller can hang up and rejoin while the previous card is closing.
        Task { @MainActor in
            guard controller.state == expected else { return }
            switch action {
            case .takeNotes: await controller._testTapAccept()
            case .reconnect: await controller._testTapReconnect()
            case .skip: await controller._testTapDismiss()
            case .timedOut: controller._testSuggestionTimedOut()
            }
        }
    }
}

/// Clickable without taking keyboard focus from the meeting app.
@MainActor
final class MeetingPillPanel: NSPanel {
    static let windowLevel: NSWindow.Level = .screenSaver

    static func edgeWidth(on screen: IslandScreenDescriptor) -> CGFloat {
        let inset = screen.edge.side.horizontal ? 10 : EdgeFanLayout.triggerRadius + EdgeInputLayout.gap
        return screen.visibleFrame.width - 10 - inset
    }

    static func suggestionFrame(on screen: IslandScreenDescriptor, ribbon: EdgeMeetingRibbon = .detected) -> NSRect {
        let size = ribbon.size(fitting: edgeWidth(on: screen))
        return EdgePopupLayout(anchor: screen.edge).place(size, in: screen.visibleFrame, kind: .request)
    }

    private let controller: MeetingPillController
    private var cancellables = Set<AnyCancellable>()

    init(controller: MeetingPillController) {
        self.controller = controller

        let initialScreen = IslandScreenResolver.currentDescriptor()
        let initialFrame = Self.suggestionFrame(on: initialScreen)

        super.init(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        PrivacyPreferences.shared.trackScreenshotProtection(of: self)

        self.isFloatingPanel = true
        self.level = Self.windowLevel
        self.collectionBehavior = [
            // High-level (.screenSaver) overlay must opt in to foreign apps'
            // full-screen Spaces, else it vanishes over e.g. Dia fullscreen.
            // WHY: docs/decisions/2026-06-24-overlay-foreign-fullscreen.md
            .canJoinAllApplications,
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary,
        ]
        self.isOpaque = false
        // Keep a continuous window surface when the pointer crosses the
        // clear seams between the three glass shapes. One alpha step
        // covers only the tightly fitted prompt, including the 8 pt gaps.
        self.backgroundColor = NSColor.black.withAlphaComponent(1.0 / 255)
        self.hasShadow = false
        // SwiftUI installs an active tracking area. Accept movement in
        // this non-key panel before a click, while the call keeps focus.
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.isMovable = false
        self.hidesOnDeactivate = false

        let host = MeetingPromptHost(rootView: MeetingPillView(
            controller: controller, edgeSide: initialScreen.edge.side, edgeWidth: Self.edgeWidth(on: initialScreen)
        ))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: initialFrame.size)
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        self.contentView = host

        controller.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newState in
                guard let self else { return }
                self.applyState(newState)
            }
            .store(in: &cancellables)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: IslandScreenCache.didRefreshNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: IslandScreenResolver.selectionDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        // Movement on a non-key panel can arrive before SwiftUI's onHover.
        // Keep it local to the prompt and leave clicks and keys to AppKit.
        switch event.type {
        case .mouseMoved, .mouseEntered, .mouseExited:
            if let host = contentView as? MeetingPromptHost {
                let choice = event.type == .mouseExited ? nil : host.rootView.controller.state.edgeRibbon
                    .hover(at: event.locationInWindow, width: host.bounds.width)
                if host.rootView.hovered != choice { host.rootView.hovered = choice }
                if event.type == .mouseMoved { return }
            }
        default: break
        }
        super.sendEvent(event)
    }

    override func constrainFrameRect(
        _ frameRect: NSRect,
        to screen: NSScreen?
    ) -> NSRect {
        frameRect
    }

    @objc private func handleScreenChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshFrame(for: self.controller.state)
        }
    }

    private func refreshFrame(for state: MeetingPillState) {
        let screen = IslandScreenResolver.currentDescriptor()

        switch state {
        case .hidden, .recording, .paused:
            return
        case .suggesting, .suggestingReconnect:
            let width = Self.edgeWidth(on: screen)
            if let host = contentView as? MeetingPromptHost,
               host.rootView.edgeSide != screen.edge.side || host.rootView.edgeWidth != width {
                var view = host.rootView
                view.edgeSide = screen.edge.side
                view.edgeWidth = width
                host.rootView = view
            }
            let size = state.edgeRibbon.size(fitting: width)
            EdgePopupCoordinator.shared.position(self, for: .meeting, size: size)
            contentView?.frame = NSRect(origin: .zero, size: size)
        }
    }

    private func applyState(_ newState: MeetingPillState) {
        if let host = contentView as? MeetingPromptHost, host.rootView.hovered != nil {
            host.rootView.hovered = nil
        }
        switch newState {
        case .hidden, .recording, .paused:
            hasShadow = Self.hasWindowShadow(for: newState)
            EdgePopupCoordinator.shared.remove(self, for: .meeting)
            orderOut(nil)
        case .suggesting, .suggestingReconnect:
            hasShadow = Self.hasWindowShadow(for: newState)
            refreshFrame(for: newState)
            orderFrontRegardless()
        }
    }

    static func hasWindowShadow(for state: MeetingPillState) -> Bool {
        switch state {
        case .hidden, .suggesting, .suggestingReconnect, .recording, .paused:
            false
        }
    }
}

final class MeetingPromptHost: NSHostingView<MeetingPillView> {
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
