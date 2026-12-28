import AppKit
import Combine
import SwiftUI

/// What the chip beside Edge says for each suggestion.
struct AdaptiveQuestionCopy: Equatable {
    let before: String
    let words: [String]
    let after: String
    /// Why it asks, or where the word will be deleted.
    let caption: String
    /// The answers in words, for VoiceOver.
    let no: String
    let yes: String
    /// After a Yes, behind the words.
    let saved: String

    init(_ suggestion: AdaptiveSuggestion) {
        let fixed = "you keep fixing it", undone = "you keep undoing it"
        switch suggestion {
        case .vocabAdd(let term):
            (before, words, after, caption) = ("Add", [term], "to Vocab?", fixed)
            (no, yes, saved) = ("Don’t add", "Add", "added to Vocab")
        case .replaceAdd(let rule):
            (before, words, after, caption) = ("Replace", [rule.heard, rule.wanted], "?", fixed)
            (no, yes, saved) = ("Don’t replace", "Replace", "from now on")
        case .fillerAdd(let term, let setOff):
            (before, words, after, caption) = ("Add", [term], "to Filler?", setOff ? "only between pauses" : "everywhere")
            (no, yes, saved) = ("Don’t add", "Add", "added to Filler")
        case .vocabRemove(let term):
            (before, words, after, caption) = ("Remove", [term], "from Vocab?", undone)
            (no, yes, saved) = ("Keep", "Remove", "removed from Vocab")
        case .replaceRemove(let rule):
            (before, words, after, caption) = ("Stop replacing", [rule.heard, rule.wanted], "?", undone)
            (no, yes, saved) = ("Keep replacing", "Stop replacing", "is off")
        case .fillerRemove(let term):
            (before, words, after, caption) = ("Remove", [term], "from Filler?", "you keep typing it back")
            (no, yes, saved) = ("Keep", "Remove", "removed from Filler")
        case .vocabFull(let term, let usage):
            (before, words, after, caption) = ("Make room for", [term], "in Vocab?", "\(usage.used) of \(usage.limit) used")
            (no, yes, saved) = ("Not now", "Open Vocab", "")
        }
    }

    /// The whole question, read by VoiceOver with the full words.
    var label: String {
        let subject = words.map { "“\($0)”" }.joined(separator: " with ")
        return "\(before) \(subject)\(after == "?" ? "" : " ")\(after) \(caption)"
    }

    /// The beginning and the end of a word too long for one line.
    static func short(_ word: String, limit: Int) -> String {
        guard word.count > limit else { return word }
        let head = (limit - 1) * 2 / 3
        return word.prefix(head).trimmingCharacters(in: .whitespaces) + "…"
            + word.suffix(limit - 1 - head).trimmingCharacters(in: .whitespaces)
    }
}

/// The question or its result in one line: the words stand out, the rest is quiet.
private struct AdaptiveChipTitle: View {
    let copy: AdaptiveQuestionCopy
    @ObservedObject var press = AdaptiveChipPress()
    let saved: Bool

    var body: some View {
        // A question mark stands right behind the last word.
        let joined = !saved && copy.after == "?"
        HStack(spacing: 5) {
            if !saved { Text(copy.before).foregroundStyle(.white.opacity(0.72)) }
            ForEach(Array(copy.words.enumerated()), id: \.offset) { index, word in
                if index > 0 {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Text(AdaptiveQuestionCopy.short(word, limit: copy.words.count > 1 ? 20 : 32)
                    + (joined && index == copy.words.count - 1 ? "?" : ""))
                    .foregroundStyle(.white)
            }
            if !joined { Text(saved ? copy.saved : copy.after).foregroundStyle(.white.opacity(0.72)) }
        }
        .font(.system(size: 13, weight: .semibold))
        .tracking(-0.14)
        .lineLimit(1)
        .fixedSize()
        .frame(height: 16)
    }
}

/// AppKit takes the first click while another app keeps keyboard focus.
/// Pass its press through to the existing SwiftUI button styles.
final class AdaptiveChipPress: ObservableObject {
    @Published var button: AdaptiveDictationPanel.Button?

    var answer: Bool? {
        switch button {
        case .yes: return true
        case .no: return false
        default: return nil
        }
    }
}

/// The question: one line and the time left, with the keycaps of an Agent
/// request as its two answers. Same height and surface as the meeting question.
struct AdaptiveQuestionChip: View {
    static let height: CGFloat = 52

    let copy: AdaptiveQuestionCopy
    @ObservedObject var press = AdaptiveChipPress()
    var seconds: TimeInterval = AdaptiveDictation.questionSeconds
    /// The bar shrinks toward the light, as the meeting question's does.
    var side = IslandPosition.right
    let onAnswer: (Bool) -> Void
    /// The pointer came over the chip or left it: the wait pauses and restarts.
    var onHold: (Bool) -> Void = { _ in }
    var onAnswersFrame: (CGRect) -> Void = { _ in }

    @State private var remaining: CGFloat = 1
    @State private var pointed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 15) {
            VStack(alignment: .leading, spacing: 3) {
                AdaptiveChipTitle(copy: copy, saved: false)
                HStack(spacing: 8) {
                    Text(copy.caption)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .fixedSize()
                    // The time left before the question leaves as "not now".
                    GeometryReader { proxy in
                        ZStack(alignment: side == .left ? .leading : .trailing) {
                            Capsule().fill(.white.opacity(0.14))
                            Capsule()
                                .fill(LinearGradient(colors: [Color(red: 0.58, green: 0.85, blue: 1),
                                                              Color(red: 0.77, green: 0.71, blue: 1)],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: proxy.size.width * remaining)
                        }
                    }
                    .frame(minWidth: 28)
                    .frame(height: 2.5)
                }
                .frame(height: 13)
            }
            .fixedSize()
            .accessibilityHidden(true)
            ApprovalChoices(accept: HotkeyConfiguration.agentAccept.contents,
                            decline: HotkeyConfiguration.agentDecline.contents,
                            allowTitle: copy.yes, denyTitle: copy.no, enabled: true,
                            selected: press.answer, choose: onAnswer)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(AdaptiveChipSurface.space)) } action: { onAnswersFrame($0) }
        }
        .padding(.leading, 17)
        .padding(.trailing, 9)
        .modifier(AdaptiveChipSurface(height: Self.height))
        .onHover {
            pointed = $0
            onHold($0)
        }
        .task(id: pointed) {
            withAnimation(nil) { remaining = 1 }
            guard !pointed else { return }
            guard reduceMotion else {
                return withAnimation(.linear(duration: seconds)) { remaining = 0 }
            }
            // Reduce Motion: the time left still shows, in still steps.
            for left in stride(from: seconds - 1, through: 0, by: -1) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                remaining = left / seconds
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(copy.label)
    }
}

/// What a Yes did, with Undo, for a moment.
struct AdaptiveSavedChip: View {
    let copy: AdaptiveQuestionCopy
    @ObservedObject var press = AdaptiveChipPress()
    let onUndo: () -> Void
    var onUndoFrame: (CGRect) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(red: 0.36, green: 0.86, blue: 0.52))
                AdaptiveChipTitle(copy: copy, saved: true)
            }
            Button(action: onUndo) {
                Text("Undo")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 30)
                    .background(.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 14, style: .circular))
            }
            .modifier(EdgeButton(radius: 14))
            .environment(\.islandHoverNativePressed, press.button == .undo)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(AdaptiveChipSurface.space)) } action: { onUndoFrame($0) }
        }
        .padding(.leading, 17)
        .padding(.trailing, 7)
        .modifier(AdaptiveChipSurface(height: 44))
    }
}

/// The meeting question's surface beside Edge.
private struct AdaptiveChipSurface: ViewModifier {
    /// The chip fills its panel, so this is the panel's own space, untouched
    /// by the scale of the entrance.
    static let space = "adaptive-chip"
    let height: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: min(23, height / 2), style: .circular)
        content
            .frame(height: height)
            .background {
                shape.fill(LinearGradient(colors: [
                    Color(red: 0.153, green: 0.169, blue: 0.212).opacity(opaque ? 1 : 0.97),
                    Color(red: 0.078, green: 0.082, blue: 0.11).opacity(opaque ? 1 : 0.98)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(shape.strokeBorder(.white.opacity(0.15), lineWidth: 0.75))
            }
            .fixedSize()
            .coordinateSpace(.named(Self.space))
            .environment(\.islandEdgeStyle, true)
            .environment(\.colorScheme, .dark)
    }
}

/// The chip's panel beside Edge: never key, so typing goes on. In an inactive
/// app's non-activating panel AppKit can keep the first click from SwiftUI, so
/// the panel answers a click on a button itself.
/// WHY: docs/bugs/2026-09-04-island-answer-close-first-mouse.md
@MainActor
final class AdaptiveDictationPanel: NSPanel {
    enum Button: Hashable { case yes, no, undo }

    private let feature: AdaptiveDictation
    private let popups: EdgePopupCoordinator
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    /// Option-Y and Option-N, taken only while the question is shown.
    struct Keys {
        var start: (@escaping @MainActor (Bool) -> Void) -> Void
        var stop: () -> Void

        @MainActor static func global() -> Keys {
            let keys = AgentApprovalHotkeys(acceptID: CarbonHotkeyMonitor.adaptiveYesHotKeyID,
                                            declineID: CarbonHotkeyMonitor.adaptiveNoHotKeyID)
            return Keys(start: { _ = keys.start($0) }, stop: { keys.stop() })
        }
    }

    private let keys: Keys
    private(set) var frames: [Button: CGRect] = [:]
    let pointer = AdaptiveChipPress()
    private var pressed: Button?
    private var keyGeneration = 0
    private var leaving = 0
    private var cancellables = Set<AnyCancellable>()

    init(feature: AdaptiveDictation, popups: EdgePopupCoordinator? = nil, keys: Keys? = nil) {
        self.feature = feature
        self.keys = keys ?? .global()
        self.popups = popups ?? .shared
        super.init(contentRect: NSRect(x: 0, y: 0, width: 290, height: AdaptiveQuestionChip.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        PrivacyPreferences.shared.trackScreenshotProtection(of: self)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        host.sizingOptions = []
        contentView = host
        feature.isPointed = { [weak self] in self.map { $0.isVisible && $0.frame.contains(NSEvent.mouseLocation) } ?? false }
        feature.$question.combineLatest(feature.$saved)
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] question, saved in self?.show(question: question, saved: saved) }
            .store(in: &cancellables)
        // An Agent request registers the same two keys right after this value
        // changes, and macOS gives a key to one owner: free them at once.
        AppState.shared.$agentApprovalActive.filter { $0 }
            .sink { [weak self] _ in
                self?.keyGeneration &+= 1
                self?.keys.stop()
            }
            .store(in: &cancellables)
        for change in [IslandScreenCache.didRefreshNotification, IslandScreenResolver.selectionDidChangeNotification] {
            NotificationCenter.default.publisher(for: change)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.isVisible, self.leaving == 0 else { return }
                    self.popups.position(self, for: .adaptive, size: self.frame.size)
                }
                .store(in: &cancellables)
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private func show(question: AdaptiveSuggestion?, saved: AdaptiveSuggestion?) {
        AppState.shared.adaptiveCardAttached = question != nil || saved != nil
        keyGeneration &+= 1
        if let question, !AppState.shared.agentApprovalActive {
            let generation = keyGeneration
            keys.start { [weak self] yes in
                guard let self, self.keyGeneration == generation, self.feature.question == question,
                      !AppState.shared.agentApprovalActive, !AppState.shared.caseKeyApprovalActive else { return }
                self.feature.answer(yes)
            }
        } else {
            keys.stop()
        }
        guard fill(question: question, saved: saved) else { return leave() }
        leaving = 0
        alphaValue = 1
        orderFrontRegardless()
    }

    private func leave() {
        popups.remove(self, for: .adaptive)
        guard isVisible else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return orderOut(nil) }
        leaving += 1
        let token = leaving
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.13
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A new chip may have come meanwhile.
                guard let self, self.leaving == token else { return }
                self.leaving = 0
                self.orderOut(nil)
                self.host.rootView = AnyView(EmptyView())
            }
        }
    }

    /// Content and place without showing the panel; false when there is
    /// nothing to show.
    func fill(question: AdaptiveSuggestion?, saved: AdaptiveSuggestion?) -> Bool {
        frames = [:]
        pressed = nil
        pointer.button = nil
        let side = popups.edgeSide
        let size: CGSize
        if let question {
            let copy = AdaptiveQuestionCopy(question)
            size = Self.measure(AdaptiveQuestionChip(copy: copy, onAnswer: { _ in }))
            host.rootView = AnyView(AdaptiveQuestionChip(
                copy: copy, press: pointer, side: side,
                onAnswer: { [feature] in feature.answer($0) },
                onHold: { [feature] in feature.hold($0) },
                onAnswersFrame: { [weak self] in
                    let width = max(0, ($0.width - ApprovalChoices.spacing) / 2)
                    self?.frames[.yes] = $0.divided(atDistance: width, from: .minXEdge).slice
                    self?.frames[.no] = $0.divided(atDistance: width, from: .maxXEdge).slice
                }
            // A new question is a new chip: its bar starts full.
            ).modifier(EdgeSurfaceEntrance(side: side)).id(copy.label))
        } else {
            guard let saved else { return false }
            let copy = AdaptiveQuestionCopy(saved)
            size = Self.measure(AdaptiveSavedChip(copy: copy) {})
            host.rootView = AnyView(AdaptiveSavedChip(
                copy: copy, press: pointer,
                onUndo: { [feature] in feature.undo() },
                onUndoFrame: { [weak self] in self?.frames[.undo] = $0 }
            ).modifier(EdgeSurfaceEntrance(side: side)))
        }
        popups.position(self, for: .adaptive, size: size)
        host.frame = NSRect(origin: .zero, size: size)
        return true
    }

    /// The panel's own host leaves the window's size alone (sizingOptions), so
    /// it reports none; a host of its own measures the chip.
    private static func measure(_ chip: some View) -> CGSize {
        let size = NSHostingView(rootView: chip).fittingSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            pressed = button(at: event.locationInWindow)
            pointer.button = pressed
            if pressed != nil { return }
        case .leftMouseDragged where pressed != nil:
            pointer.button = button(at: event.locationInWindow) == pressed ? pressed : nil
            return
        case .leftMouseUp where pressed != nil:
            let released = button(at: event.locationInWindow)
            pointer.button = nil
            defer { pressed = nil }
            if released == pressed { press(released) }
            return
        default:
            break
        }
        super.sendEvent(event)
    }

    /// SwiftUI reports frames from the top left, AppKit's events from the bottom left.
    func button(at point: NSPoint) -> Button? {
        let top = CGPoint(x: point.x, y: host.bounds.height - point.y)
        return frames.first { $0.value.contains(top) }?.key
    }

    private func press(_ button: Button?) {
        switch button {
        case .yes: feature.answer(true)
        case .no: feature.answer(false)
        case .undo: feature.undo()
        case nil: break
        }
    }
}
