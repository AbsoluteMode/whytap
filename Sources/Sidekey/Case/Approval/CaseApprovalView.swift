import AppKit
import Combine
import SwiftUI
import WhytapCaseKit

/// Key use shares the Agent review surface. Connecting a harness keeps
/// its attached card and confirmation.
struct CaseApprovalView: View {
    let request: CaseApprovalRequest
    let width: CGFloat
    let pendingCount: Int
    let isArmed: Bool
    let onChoose: (CaseApprovalOutcome) -> Void
    var reviewLimit: CGFloat = 270
    var optionHeld = false
    var timedMinutes: Int? = nil
    var onTimedMinutesChange: (Int) -> Void = { _ in }
    var onMinutesEditingChange: (Bool) -> Void = { _ in }
    /// Whytap's own icon on the harness card; the running app's by default.
    var appIcon: NSImage? = nil

    @State private var validTimedInput = true
    @State private var editingMinutes = false
    @State private var hoveringMinutes = false
    @FocusState private var timedFocused: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let bottomCornerRadius: CGFloat = 18
    static let accent = Color(red: 0.18, green: 0.43, blue: 0.96)

    // MARK: Copy (pure, tested)

    static func titleText(_ r: CaseApprovalRequest) -> String {
        "\(r.appName) wants to run a command"
    }

    static func keysText(_ r: CaseApprovalRequest) -> String {
        "\(r.projectName): \(r.keyNames.joined(separator: ", "))"
    }

    /// The harness access prompt. WHY: .project-docs/decisions/2026-11-20-harness-access.md
    static func harnessTitle(_ client: HarnessClient) -> String {
        switch client.scope {
        case .harness: return "Give \(client.name) access to Whytap?"
        // A dictation app gets one thing, and the question names it.
        // WHY: .project-docs/decisions/2026-11-24-drop-live-for-dictation-clients.md
        case .liveDictation: return "Let \(client.name) show your dictation?"
        }
    }

    /// Not shown on the card (the user asked for one line); read by VoiceOver.
    static let harnessDetail = "It can read your meetings and change settings for you. Case keys keep their own approval."
    static func liveDictationDetail(_ name: String) -> String {
        "While you dictate into \(name), it shows your words in its own field as you speak, and Whytap's island does not. It gets nothing you dictate into other apps, and no meetings, settings or Case keys."
    }

    static func harnessDetail(for client: HarnessClient) -> String {
        client.scope == .liveDictation ? liveDictationDetail(client.name) : harnessDetail
    }

    /// The card overlaps the island's bottom edge by this much, so no line of
    /// the island's rim or of the desktop shows between the two surfaces.
    static let islandSeam: CGFloat = 1

    static func harnessConnectedTitle(_ client: HarnessClient) -> String {
        "\(client.name) connected"
    }

    /// The bundled brand mark and its tint on the black card.
    static func harnessMark(_ client: HarnessClient) -> (asset: String?, tint: Color) {
        switch client.identity.signingIdentifier {
        case "com.anthropic.claude-code": return ("claude-code", Color(red: 0.85, green: 0.47, blue: 0.34))
        case "codex": return ("codex", .white)
        default: return (nil, .white)
        }
    }

    static func timedTitle(minutes: Int) -> String {
        "Allow for \(minutes) min"
    }

    var body: some View {
        if let harness = request.harness {
            harnessContent(harness)
                .padding(.horizontal, 12)
                .padding(.top, 8 + Self.islandSeam)
                .padding(.bottom, 12)
                .frame(width: width, alignment: .leading)
                .background(alignment: .top) {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: Self.bottomCornerRadius,
                        bottomTrailingRadius: Self.bottomCornerRadius,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                    .fill(Color.black)
                }
                .environment(\.colorScheme, .dark)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(Self.harnessTitle(harness)) \(Self.harnessDetail(for: harness))")
        } else if let job = request.job {
            jobContent(job)
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("case.approval.job")
        } else if let projects = request.projectsToDelete {
            deletionContent(projects)
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .contain)
        } else {
            secretsContent
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(Self.titleText(request)). \(Self.keysText(request))")
        }
    }

    static func deletionTitle(_ projects: [CaseProjectRemoval]) -> String {
        let count = projects.reduce(0) { $0 + $1.keyCount }
        return "Delete \(projects.count) \(projects.count == 1 ? "project" : "projects") and \(count) \(count == 1 ? "key" : "keys")?"
    }

    static func deletionList(_ projects: [CaseProjectRemoval]) -> String {
        projects.map { "\($0.name)  ·  \($0.keyCount) \($0.keyCount == 1 ? "key" : "keys")" }
            .joined(separator: "\n")
    }

    private func deletionContent(_ projects: [CaseProjectRemoval]) -> some View {
        let choices = ApprovalChoices(
            accept: CaseApprovalKey.yes.contents, decline: CaseApprovalKey.no.contents,
            allowTitle: "Delete selected projects", denyTitle: "Cancel", enabled: isArmed,
            optionHeld: optionHeld && isArmed, destructive: true
        ) { allow in onChoose(allow ? .allow : .deny) }
        let longName = request.appName.count > 24 || request.appName.contains(where: \.isNewline)
        let detail = (longName ? request.appName + "\n\n" : "") + Self.deletionList(projects)
        return ApprovalCard(heading: longName ? "Case · Delete" : "\(request.appName) · Case",
                            title: Self.deletionTitle(projects), subtitle: "Only on this Mac. This can’t be undone.",
                            detail: detail, pendingCount: pendingCount, reviewLimit: reviewLimit, choices: choices) {
            Image(systemName: "trash.fill").foregroundStyle(.red)
        } footer: { EmptyView() }
    }

    /// The broker supplies the reviewed script, never the values of the requested keys.
    static func jobReview(_ job: CaseJobSpec, caller: String, script: String) -> String {
        let name = caller.components(separatedBy: .controlCharacters.union(.newlines)).joined(separator: " ")
        return """
        From     \(name)
        Job      \(job.label)
        Project  \(job.project)
        Keys     \(job.keys.joined(separator: ", "))

        Script   \(job.script)
        \(script)
        """
    }

    private func jobContent(_ job: CaseJobSpec) -> some View {
        let choices = ApprovalChoices(
            accept: CaseApprovalKey.yes.contents, decline: CaseApprovalKey.no.contents,
            allowTitle: "Continue to Touch ID", denyTitle: "Cancel", enabled: isArmed,
            optionHeld: optionHeld && isArmed
        ) { allow in onChoose(allow ? .allow : .deny) }
        return ApprovalCard(heading: "Case · Job", title: "Allow background access?",
                            subtitle: "Confirm with Touch ID to let this job use these keys on every run without asking again.",
                            detail: Self.jobReview(job, caller: request.appName, script: request.command),
                            monospaced: true, pendingCount: pendingCount, reviewLimit: reviewLimit,
                            choices: choices) {
            Image(systemName: "touchid").foregroundStyle(Color(red: 0.42, green: 0.82, blue: 1))
        } footer: { EmptyView() }
    }

    private var secretsContent: some View {
        let keys = request.keyNames.joined(separator: ", ")
        let action = request.keyNames.count == 1 ? "Use key" : "Use keys"
        // Keep an unusually long caller name in the scrollable review.
        let longName = request.appName.count > 24 || request.appName.contains(where: \.isNewline)
        let title = longName ? "\(request.appName)\n\(keys)" : keys
        let choices = ApprovalChoices(
            accept: CaseApprovalKey.yes.contents, decline: CaseApprovalKey.no.contents,
            allowTitle: "Allow once", denyTitle: "Deny", enabled: isArmed, optionHeld: optionHeld && isArmed
        ) { allow in onChoose(allow ? .allow : .deny) }
        return ApprovalCard(heading: "\(longName ? "Case" : request.appName) · \(action)",
                            title: title.isEmpty ? request.projectName : title,
                            subtitle: title.isEmpty ? "" : request.projectName,
                            detail: request.command, monospaced: true, inlineSubtitle: true,
                            pendingCount: pendingCount, reviewLimit: reviewLimit,
                            detailLabel: "Command: \(request.command)", choices: choices) {
            Image(systemName: "key.horizontal.fill")
                .foregroundStyle(Color(red: 0.42, green: 0.82, blue: 1))
        } footer: {
            if CaseViewModel.timedApprovalRange.contains(request.timedMinutes) { timedAccess }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isArmed)
    }

    private var timedAccess: some View {
        let enabled = isArmed && validTimedInput && CaseViewModel.timedApprovalRange.contains(selectedMinutes)
        let field = RoundedRectangle(cornerRadius: 8, style: .continuous).inset(by: 3)
        let border: Color = !validTimedInput ? .orange : editingMinutes ? .accentColor
            : .white.opacity(hoveringMinutes ? 0.52 : 0.26)
        return HStack(spacing: 5) {
            Text("Allow for")
            CaseApprovalMinutesField(value: selectedMinutes, onChange: onTimedMinutesChange,
                                     onEditingChange: {
                                         editingMinutes = $0
                                         onMinutesEditingChange($0)
                                     }, onValidityChange: { validTimedInput = $0 })
                .frame(width: 44, height: 30)
                .background(.white.opacity(editingMinutes ? 0.17 : hoveringMinutes ? 0.15 : 0.09), in: field)
                .overlay {
                    field.strokeBorder(border, lineWidth: editingMinutes ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
                .onHover { hoveringMinutes = $0 }
            Text("min")
            Button {
                guard enabled else { return }
                onChoose(.allowTimed(minutes: selectedMinutes))
            } label: {
                HotkeyHintView.approval(CaseApprovalKey.timed.contents, optionHeld: optionHeld && enabled)
                    .frame(width: 46, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(DecisionStyle(tint: .white, chosen: false, focused: timedFocused))
            .focused($timedFocused)
            .disabled(!enabled)
            .accessibilityLabel(Self.timedTitle(minutes: selectedMinutes))
            .accessibilityHint("Option A. Allow this app to use this project without asking for the displayed minutes.")
            .help("No prompts for this agent and project for \(selectedMinutes) min")
            .accessibilityIdentifier("case.approval.timed")
        }
        .fixedSize()
        .foregroundStyle(Color(white: 0.8))
        .font(.system(size: 12, weight: .medium))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.06), value: optionHeld)
    }

    /// Who asks, in one glance: the harness's mark joined to Whytap's icon,
    /// the question and the two answers.
    private func harnessContent(_ client: HarnessClient) -> some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                CaseApprovalHarnessLink(client: client, appIcon: appIcon, lit: 0)
                    .frame(maxWidth: .infinity)
                if pendingCount > 0 { pendingBadge }
            }
            .padding(.top, 4)
            Text(Self.harnessTitle(client))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                CaseApprovalButton(title: "No", key: CaseApprovalKey.no.keycap, prominent: false) { onChoose(.deny) }
                CaseApprovalButton(title: "Yes", key: CaseApprovalKey.yes.keycap, prominent: true) { onChoose(.allow) }
            }
            .opacity(isArmed ? 1 : 0.5)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isArmed)
            .disabled(!isArmed)
            .padding(.top, 2)
        }
    }

    private var pendingBadge: some View {
        Text("+\(pendingCount)")
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.75))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color.white.opacity(0.14)))
            .accessibilityLabel("\(pendingCount) more in queue")
    }

    private var selectedMinutes: Int { timedMinutes ?? request.timedMinutes }
}

/// Native text editing in the nonactivating panel. Intermediate invalid input
/// stays visible, disables timed approval and reverts to the last valid value on
/// blur/Return. Escape restores the value from before editing, without denial.
struct CaseApprovalMinutesField: NSViewRepresentable {
    let value: Int
    let onChange: (Int) -> Void
    let onEditingChange: (Bool) -> Void
    let onValidityChange: (Bool) -> Void

    static func minutes(from text: String) -> Int? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(text), CaseViewModel.timedApprovalRange.contains(value) else { return nil }
        return value
    }

    // Give the native text editor the whole field, including its border.
    final class Editor: NSView {
        let field = CaseApprovalMinutesTextField()
        override var needsPanelToBecomeKey: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func layout() {
            super.layout()
            let height = field.intrinsicContentSize.height
            field.frame = NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let hit = super.hitTest(point) else { return nil }
            // AppKit can assign field focus before delivering mouseDown.
            // Route the entry click here, then let the editor place its caret.
            return field.currentEditor() == nil ? self : hit
        }

        override func mouseDown(with event: NSEvent) {
            field.beginReplacingMinutes()
        }
    }

    func makeNSView(context: Context) -> Editor {
        let editor = Editor()
        let field = editor.field
        editor.addSubview(field)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .center
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        field.textColor = .white
        field.stringValue = String(value)
        field.delegate = context.coordinator
        field.onEditingChange = onEditingChange
        field.setAccessibilityLabel("Temporary access, minutes")
        field.setAccessibilityHelp("1 to 240 minutes. Return saves the duration without granting access. Escape restores the previous value.")
        field.setAccessibilityIdentifier("case.approval.minutes")
        field.toolTip = "1 to 240 minutes"
        return editor
    }

    func updateNSView(_ editor: Editor, context: Context) {
        let field = editor.field
        context.coordinator.parent = self
        field.onEditingChange = onEditingChange
        if field.currentEditor() == nil { field.stringValue = String(value) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    static func dismantleNSView(_ editor: Editor, coordinator: Coordinator) {
        let field = editor.field
        field.removeWindowObserver()
        field.delegate = nil
        field.onEditingChange = { _ in }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CaseApprovalMinutesField
        private var initialValue: Int
        private var lastValidValue: Int
        init(parent: CaseApprovalMinutesField) {
            self.parent = parent
            self.initialValue = parent.value
            self.lastValidValue = parent.value
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            initialValue = parent.value
            lastValidValue = parent.value
            parent.onEditingChange(true)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let minutes = CaseApprovalMinutesField.minutes(from: field.stringValue)
            parent.onValidityChange(minutes != nil)
            field.textColor = minutes == nil ? .systemOrange : .white
            if let minutes {
                lastValidValue = minutes
                parent.onChange(minutes)
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            field.stringValue = String(lastValidValue)
            field.textColor = .white
            parent.onValidityChange(true)
            parent.onEditingChange(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)):
                lastValidValue = initialValue
                parent.onChange(initialValue)
                (control as? NSTextField)?.stringValue = String(initialValue)
            case #selector(NSResponder.insertNewline(_:)):
                break
            default: return false
            }
            // Return can end an untouched selection without a text-change notification.
            control.window?.makeFirstResponder(nil)
            parent.onEditingChange(false)
            control.window?.resignKey()
            return true
        }
    }
}

/// Reject non-digits during typing and paste, before they appear in the editor.
/// Empty/out-of-range digit drafts remain editable; the coordinator validates 1...240.
final class CaseApprovalMinutesFormatter: Formatter {
    override func string(for obj: Any?) -> String? {
        (obj as? String) ?? (obj as? NSNumber)?.stringValue
    }

    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?, for string: String,
                                 errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        guard Self.accepts(string) else { return false }
        obj?.pointee = string as NSString
        return true
    }

    override func isPartialStringValid(_ partialString: String,
                                       newEditingString newString: AutoreleasingUnsafeMutablePointer<NSString?>?,
                                       errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        Self.accepts(partialString)
    }

    private static func accepts(_ text: String) -> Bool {
        text.utf8.allSatisfy { (48...57).contains($0) }
    }
}

@MainActor
final class CaseApprovalMinutesTextField: NSTextField {
    var onEditingChange: (Bool) -> Void = { _ in }
    private var resignKeyObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        formatter = CaseApprovalMinutesFormatter()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        formatter = CaseApprovalMinutesFormatter()
    }
    override var needsPanelToBecomeKey: Bool { true }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onEditingChange(true) }
        return accepted
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func beginReplacingMinutes() {
        guard let window else { return }
        if window.canBecomeKey { window.makeKey() }
        guard window.makeFirstResponder(self), let editor = currentEditor() else { return }
        editor.selectAll(nil)
        onEditingChange(true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObserver()
        guard let window else { return }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.window?.makeFirstResponder(nil)
                self?.onEditingChange(false)
            }
        }
    }

    func removeWindowObserver() {
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = nil
    }

    deinit {
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
    }
}

/// One answer: a capsule with its title and its key, the key drawn by `HotkeyHintView`.
private struct CaseApprovalButton: View {
    let title: String
    let key: String
    let prominent: Bool
    let action: () -> Void

    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                HotkeyHintView(keys: [key], style: .keycaps, size: .compact)
            }
            .foregroundStyle(Color.white.opacity(prominent ? 1 : 0.88))
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .contentShape(Capsule())
        }
        .buttonStyle(CaseApprovalButtonStyle(prominent: prominent))
        .focused($focused)
        .overlay(Capsule().strokeBorder(focused && isEnabled ? .white.opacity(0.9) : .clear, lineWidth: 1))
        .accessibilityLabel(title)
        .accessibilityHint("Press \(key)")
    }

}

private struct CaseApprovalButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Capsule().fill(fill(pressed: configuration.isPressed)))
            .onHover { hovering = $0 }
    }

    private func fill(pressed: Bool) -> Color {
        let active = isEnabled && hovering
        if prominent {
            return CaseApprovalView.accent.opacity(isEnabled && pressed ? 0.72 : (active ? 1 : 0.9))
        }
        return .white.opacity(isEnabled && pressed ? 0.25 : (active ? 0.18 : 0.11))
    }
}

/// The harness's brand mark on a soft disk; a generic glyph for an unknown one.
private struct CaseApprovalHarnessMark: View {
    let client: HarnessClient
    var size: CGFloat = 34

    var body: some View {
        let mark = CaseApprovalView.harnessMark(client)
        ZStack {
            Circle().fill(Color.white.opacity(0.1))
            Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            if let asset = mark.asset {
                ProviderBrandIcon(assetName: asset, size: size * 0.56, color: mark.tint)
            } else {
                ProviderBrandIcon(systemName: "terminal.fill", size: size * 0.56, color: mark.tint)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The harness's mark, three dots and Whytap's icon. `lit` dots are green:
/// the connection being made, one dot at a time.
struct CaseApprovalHarnessLink: View {
    static let connectedColor = Color(red: 0.2, green: 0.78, blue: 0.35)

    let client: HarnessClient
    var appIcon: NSImage?
    let lit: Int

    var body: some View {
        HStack(spacing: 9) {
            CaseApprovalHarnessMark(client: client)
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(index < lit ? Self.connectedColor : Color.white.opacity(0.32))
                        .frame(width: 3, height: 3)
                        .scaleEffect(index < lit ? 1.35 : 1)
                }
            }
            Image(nsImage: appIcon ?? NSApp?.applicationIconImage ?? NSImage())
                .resizable()
                .interpolation(.high)
                .frame(width: 40, height: 40)
                // Whytap's icon is black: a hairline keeps its shape on the black card.
                .overlay(RoundedRectangle(cornerRadius: 7.6, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                    .padding(3.9))
        }
        .accessibilityHidden(true)
    }
}

/// Shown after Yes in place of the question: the same two marks, the dots
/// between them lighting up one by one, then the name with a checkmark.
struct CaseApprovalConnectedView: View {
    /// Dots, then the checkmark.
    static let steps = 4
    static let dotInterval: TimeInterval = 0.11

    let client: HarnessClient
    let width: CGFloat
    var appIcon: NSImage? = nil
    /// A fixed moment of the animation, for pictures; nil plays it.
    var fixedStep: Int? = nil

    @State private var played = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var step: Int { fixedStep ?? played }
    private var done: Bool { step >= Self.steps }

    var body: some View {
        VStack(spacing: 10) {
            CaseApprovalHarnessLink(client: client, appIcon: appIcon, lit: min(step, 3))
                .scaleEffect(done ? 1 : 0.97)
                .padding(.top, 4)
            HStack(spacing: 6) {
                Text(CaseApprovalView.harnessConnectedTitle(client))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CaseApprovalHarnessLink.connectedColor)
                    .scaleEffect(done ? 1 : 0.2)
                    .opacity(done ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .opacity(step == 0 ? 0.55 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8 + CaseApprovalView.islandSeam)
        .padding(.bottom, 14)
        .frame(width: width)
        .background(alignment: .top) {
            UnevenRoundedRectangle(
                topLeadingRadius: 0, bottomLeadingRadius: CaseApprovalView.bottomCornerRadius,
                bottomTrailingRadius: CaseApprovalView.bottomCornerRadius, topTrailingRadius: 0, style: .continuous
            )
            .fill(Color.black)
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .task {
            guard fixedStep == nil else { return }
            guard !reduceMotion else { return played = Self.steps }
            for next in 1...3 {
                try? await Task.sleep(nanoseconds: UInt64(Self.dotInterval * 1_000_000_000))
                withAnimation(.easeOut(duration: 0.14)) { played = next }
            }
            try? await Task.sleep(nanoseconds: UInt64(Self.dotInterval * 1_000_000_000))
            withAnimation(.spring(response: 0.34, dampingFraction: 0.58)) { played = Self.steps }
        }
    }
}

/// Hosts `CaseApprovalView` for the controller's visible prompt.
struct CaseApprovalHostView: View {
    @ObservedObject var controller: CaseApprovalController
    let width: CGFloat
    let reviewLimit: CGFloat
    let onResize: (Int, CGFloat) -> Void
    @State private var heldFor: Int?

    var body: some View {
        if let request = controller.current {
            let serial = controller.promptSerial
            CaseApprovalView(
                request: request,
                width: width,
                pendingCount: controller.pendingCount,
                isArmed: controller.isArmed,
                onChoose: { outcome in
                    guard controller.promptSerial == serial else { return }
                    controller.choose(outcome)
                },
                reviewLimit: reviewLimit,
                optionHeld: heldFor == serial && !controller.isEditingMinutes,
                timedMinutes: controller.selectedTimedMinutes,
                onTimedMinutesChange: { if controller.promptSerial == serial { controller.setTimedMinutes($0) } },
                onMinutesEditingChange: { if controller.promptSerial == serial { controller.setEditingMinutes($0) } }
            )
            // A new prompt is a new card (resets hover and the countdown).
            .id(serial)
            .task(id: serial) {
                guard request.harness == nil, controller.keysAvailable else { return }
                while !Task.isCancelled, controller.promptSerial == serial {
                    let next = controller.optionHeld ? serial : nil
                    if heldFor != next { heldFor = next }
                    do { try await Task.sleep(for: .milliseconds(30)) } catch { break }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if request.harness == nil { onResize(serial, height) }
            }
        } else if let connected = controller.connected {
            CaseApprovalConnectedView(client: connected, width: width)
        }
    }
}

/// Borderless non-activating panel that attaches the prompt directly under the
/// island (under the meeting nudge or the agent answer card when one is up), at
/// the island's width. A
/// separate panel like `MeetingPillPanel`, so its buttons get clicks without
/// widening the island window's hit zones. It becomes key only for an explicit
/// click in the minutes field; otherwise answer keys come from `CaseApprovalKeyTap`.
@MainActor
final class CaseApprovalPanel: NSPanel {
    private let controller: CaseApprovalController
    private let host: CaseApprovalHostingView
    private let present: @MainActor (NSPanel) -> Void
    private var cancellables = Set<AnyCancellable>()

    init(controller: CaseApprovalController, present: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() }) {
        self.controller = controller
        self.present = present
        host = CaseApprovalHostingView(rootView: AnyView(EmptyView()))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 312, height: 140),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces, .stationary, .ignoresCycle,
                              .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = host
        // A request must not select its only text field when the panel gets key status.
        // WHY: docs/decisions/2026-10-21-case-approval-minutes-input.md
        initialFirstResponder = host

        // Both the Settings and Hover shortcut recorders own their input.
        AppState.shared.$hotkeyRecordingActive
            .removeDuplicates()
            .sink { [weak controller] in controller?.setRecordingShortcut($0) }
            .store(in: &cancellables)
        // Release the old field editor synchronously before a queued prompt
        // replaces its view. Visibility can stay true across that transition.
        controller.$promptSerial
            .removeDuplicates()
            .sink { [weak self] _ in self?.finishMinutesEditing() }
            .store(in: &cancellables)
        // A queued request can change both height and attachment while
        // the panel stays visible (key use ↔ harness connection).
        controller.$promptSerial
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshFrameIfVisible() }
            .store(in: &cancellables)
        controller.$current
            .combineLatest(controller.$connected)
            .map { $0 != nil || $1 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in self?.apply(visible: visible) }
            .store(in: &cancellables)
        // The prompt gives way to its shorter confirmation: fit the panel to it.
        controller.$connected
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshFrameIfVisible() }
            .store(in: &cancellables)
        AppState.shared.$meetingSuggestionActive
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshFrameIfVisible() }
            .store(in: &cancellables)
        AppState.shared.$agentAnswerCardHeight
            .combineLatest(AppState.shared.$casePin.map { $0 != nil }.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshFrameIfVisible() }
            .store(in: &cancellables)
        for name in [NSApplication.didChangeScreenParametersNotification,
                     IslandScreenResolver.selectionDidChangeNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshFrameIfVisible() }
                .store(in: &cancellables)
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Gap between the agent answer card and the prompt under it.
    static let agentCardGap: CGFloat = 6

    /// Where the card goes: centered under the island, below the meeting nudge or
    /// the agent answer card (which hangs `agentWingGap` under the island) if shown.
    /// The built-in agent running `whytap case run` shows both at once.
    /// Harness and layout-switch cards retain their original attached placement.
    static func frame(islandFrame: NSRect, cardHeight: CGFloat, meetingNudgeVisible: Bool,
                      agentAnswerHeight: CGFloat = 0, attached: Bool = true) -> NSRect {
        let nudge = meetingNudgeVisible ? MeetingPillPanel.suggestionNudgeHeight : 0
        let agent = agentAnswerHeight > 0
            ? IslandFrameLayout.agentWingGap + agentAnswerHeight + agentCardGap : 0
        let gap = attached ? -CaseApprovalView.islandSeam : IslandAgentAnswerPanelView.approvalGap
        let top = islandFrame.minY - max(nudge, agent) - (agent > 0 ? 0 : gap)
        return NSRect(x: islandFrame.midX - islandFrame.width / 2, y: top - cardHeight,
                      width: islandFrame.width, height: cardHeight)
    }

    private func apply(visible: Bool) {
        if visible {
            sharingType = PrivacyPreferences.shared.screenshotProtectionEnabled ? .none : .readOnly
            refreshFrame()
            finishMinutesEditing()
            present(self)
        } else {
            finishMinutesEditing()
            orderOut(nil)
        }
    }

    private func finishMinutesEditing() {
        makeFirstResponder(host)
        if isKeyWindow { resignKey() }
        controller.setEditingMinutes(false)
    }

    private func refreshFrameIfVisible() {
        guard isVisible else { return }
        refreshFrame()
    }

    private func refreshFrame() {
        let screen = IslandScreenResolver.currentDescriptor()
        let islandFrame = IslandFrameLayout.islandFrame(on: screen)
        let top = targetFrame(islandFrame: islandFrame, height: 0).maxY
        // Leave room for the header, duration row, scroll hint and margins
        // even when an Agent answer already occupies most of a small screen.
        let limit = min(270, max(64, top - screen.visibleFrame.minY - 160))
        host.rootView = AnyView(CaseApprovalHostView(controller: controller, width: islandFrame.width,
                                                    reviewLimit: limit) {
            [weak self] serial, height in
            // Scroll content is measured by SwiftUI after the first layout.
            // Update only the window frame, preserving focus and scroll state.
            DispatchQueue.main.async {
                guard let self, self.controller.promptSerial == serial, self.controller.current != nil,
                      self.frame.height != ceil(height),
                      IslandFrameLayout.islandFrame(on: IslandScreenResolver.currentDescriptor()) == islandFrame
                else { return }
                self.position(islandFrame: islandFrame, height: ceil(height))
            }
        })
        position(islandFrame: islandFrame, height: ceil(host.fittingSize.height))
    }

    private func targetFrame(islandFrame: NSRect, height: CGFloat) -> NSRect {
        Self.frame(islandFrame: IslandCasePin.anchor(below: islandFrame, pinned: AppState.shared.casePin != nil),
                   cardHeight: height,
                   meetingNudgeVisible: AppState.shared.meetingSuggestionActive,
                   agentAnswerHeight: AppState.shared.agentAnswerCardHeight,
                   attached: controller.current?.harness != nil || controller.connected != nil)
    }

    private func position(islandFrame: NSRect, height: CGFloat) {
        let target = targetFrame(islandFrame: islandFrame, height: max(height, 1))
        setFrame(target, display: true, animate: false)
        host.frame = NSRect(origin: .zero, size: target.size)
    }
}

/// Buttons work on first click without acquiring keyboard focus. The native
/// minutes field explicitly requests key status when the person edits it.
private final class CaseApprovalHostingView: NSHostingView<AnyView> {
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
