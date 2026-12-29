import SwiftUI

// WHY: .project-docs/decisions/2026-12-27-live-mac-review.md
/// Display only. A decision always addresses the original prompt and
/// its single-use ticket. Never derive an action from the visible text.
struct AgentReviewSummary {
    let label: String
    let appName: String?
    let bundleID: String?
    let details: String
    private(set) var delivery: Delivery?

    struct Delivery {
        let heading: String
        let preview: String
        let question: String?
        let intent: LiveMacIntent

        func fallback(russian: Bool) -> String {
            if intent == .publish { return russian ? "Опубликовать?" : "Publish this?" }
            return russian ? "Отправить?" : "Send this?"
        }

        init(intent: LiveMacIntent, app: String?, recipient: String?, text: String?, question: String? = nil) {
            self.intent = intent
            self.question = LiveReviewVoice.question(question)
            let target = recipient?.split(whereSeparator: \.isNewline).first.map(String.init)
            heading = [intent.title, app, target == app ? nil : target].compactMap { $0 }.joined(separator: " · ")
            preview = (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }

    func spokenLabel(for prompt: PermissionPrompt) -> String {
        if let delivery { return delivery.heading }
        guard let intent = prompt.reviewIntent else { return label }
        return intent.title + (appName.map { " in " + $0 } ?? "") + "?"
    }

    init(_ prompt: PermissionPrompt) {
        // Only a native Mac tool supplies this field. Do not let arguments
        // on a connector choose a different application's name or icon.
        if prompt.isComputerAction || prompt.toolName == "mcp__whytap__" + AgentWorkCommand.macInspect.name {
            let fields = (try? JSONSerialization.jsonObject(with: Data(prompt.inputJSON.utf8)) as? [String: Any]) ?? [:]
            let identity = fields["Application"] as? String ?? ""
            if let split = identity.range(of: " (", options: .backwards), identity.hasSuffix(")"),
               split.lowerBound != identity.startIndex, split.upperBound < identity.endIndex {
                appName = String(identity[..<split.lowerBound])
                bundleID = String(identity[split.upperBound...].dropLast())
            } else {
                appName = identity.isEmpty ? nil : identity
                bundleID = nil
            }
            label = appName.map { "Action in " + $0 } ?? "Computer Use"
            var args = ApprovalFields(values: fields)
            if let operation = args.take(["Confirmation"]), LiveMacIntent.reviewed.map(\.title).contains(operation) {
                if args.values["Control"] as? String == operation { args.values["Control"] = nil }
                let window = args.take(["Window"])
                let destination = [operation, window].compactMap { $0 }.joined(separator: " · ")
                var draft = args.take(["Draft"]) ?? ""
                let typing = args.values["action"] as? String == LiveMacCommand.textPC.rawValue
                if typing {
                    // Send already says that Return follows this text.
                    args.values["action"] = nil
                    args.values["enter"] = nil
                    draft = args.take(["text"]) ?? draft
                }
                if let intent = prompt.reviewIntent, intent == .send || intent == .publish {
                    let field = typing ? args.values["Control"] as? String : nil
                    delivery = .init(intent: intent, app: appName, recipient: field ?? window,
                                     text: draft, question: args.take(["Question"]))
                }
                details = ApprovalFields.sections(destination, draft, args.lines)
            } else {
                details = ApprovalFields.sections(prompt.title, prompt.subtitle, prompt.detail)
            }
        } else {
            let service = prompt.tool?.service
            appName = service
            bundleID = nil
            if let service, !service.isEmpty, prompt.isMessageDelivery {
                label = "Action in " + service
                if let intent = prompt.reviewIntent {
                    let fields = (try? JSONSerialization.jsonObject(with: Data(prompt.inputJSON.utf8)) as? [String: Any]) ?? [:]
                    var args = ApprovalFields(values: fields)
                    delivery = .init(intent: intent, app: service, recipient: prompt.title,
                                     text: args.take(["text", "message", "body", "content", "caption"]) ?? prompt.subtitle)
                }
            } else {
                // Keep explicit operations such as Delete file or Run command.
                label = prompt.heading
            }
            let verb = prompt.isMessageDelivery ? prompt.verb : ""
            let target = [verb, prompt.title, prompt.subtitle, prompt.attachmentPath ?? ""]
                .filter { !$0.isEmpty }.joined(separator: "\n")
            details = ApprovalFields.sections(target, prompt.detail)
        }
    }
}

/// Only local app icons and known, bundled product marks. No guessing
/// from the front app, the draft, a URL or the name of an arbitrary tool.
@MainActor
enum AgentReviewIcon {
    static func image(for summary: AgentReviewSummary, prompt: PermissionPrompt) -> NSImage? {
        if let id = summary.bundleID {
            guard !id.isEmpty, id.utf8.count < 256, id.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
            }) else { return nil }
            if let icon = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.icon { return icon }
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
                  app.isFileURL, app.pathExtension == "app", Bundle(url: app)?.bundleIdentifier == id else { return nil }
            return NSWorkspace.shared.icon(forFile: app.path)
        }
        guard let tool = prompt.tool, tool.service == summary.appName else { return nil }
        switch tool.service {
        case "Google Calendar": return CalendarSourceLogo.image(for: .provider(.google))
        case "Whytap": return CalendarSourceLogo.image(for: .whytap)
        case "Gmail": return ProviderBrandIconAsset.image(named: "gmail")
        default: break
        }
        let assets = ["Telegram": "telegram", "Slack": "slack-app", "GitHub": "github",
                      "Linear": "linear", "Asana": "asana", "Outlook": "outlook", "Zoom": "zoom"]
        if let name = assets[tool.service],
           let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "UsefulLinkIcons")
                    ?? Bundle.main.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) { return image }
        let installed = ["Telegram": "ru.keepcoder.Telegram", "Slack": "com.tinyspeck.slackmacgap",
                         "Discord": "com.hnc.Discord"]
        if let id = installed[tool.service], let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return tool.asset.flatMap { ProviderBrandIconAsset.image(named: $0) }
    }
}

struct AgentReviewCard: View {
    let prompt: PermissionPrompt
    @ObservedObject var keys: AgentApprovalKeys
    @ObservedObject private var hotkeys = HotkeyPreferences.shared
    @State private var availableWidth = EdgeAnchor.answerWidth
    let feedback: ApprovalFeedback.Frame?
    let maxHeight: CGFloat
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var measured: CGFloat = 40
    @State private var spokenHeight = Layout.regular
    @State private var icon: NSImage?
    @FocusState private var focus: Control?

    private enum Control: Hashable { case details, allow, deny }
    private enum Layout {
        static let header: CGFloat = 34
        static let button: CGFloat = 32
        static let gap: CGFloat = 6
        static let compact: CGFloat = 38
        static let regular: CGFloat = 90
        static let disclosureInset: CGFloat = 22
        static let horizontalGap: CGFloat = 7
    }

    private var voice: Bool { feedback?.voice ?? (keys.voiceRequestID == prompt.id && keys.prompt == prompt) }
    private var spoken: Bool { feedback?.voice ?? (keys.spokenRequestID == prompt.id) }
    private var active: Bool { keys.prompt == prompt && feedback == nil }
    private var resumeHeight: CGFloat { spoken && !voice && feedback == nil ? 16 : 0 }

    /// The Edge answer slot is normally 292 pt. Keep the three lenses
    /// together whenever the title can be read in full on two lines.
    static func fitsInline(title: String, width: CGFloat, choiceWidth: CGFloat) -> Bool {
        let labelWidth = width - 2 * (choiceWidth + Layout.horizontalGap) - 68
        guard labelWidth >= 76 else { return false }
        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let bounds = (title as NSString).boundingRect(
            with: NSSize(width: labelWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return ceil(bounds.height) <= Layout.header
    }

    var body: some View {
        let ticket = keys.presentation
        let summary = AgentReviewSummary(prompt)
        let width = max(ConfirmationKeyLabel.width(hotkeys.confirmations.accept.contents),
                        ConfirmationKeyLabel.width(hotkeys.confirmations.decline.contents))
        let inline = !spoken && Self.fitsInline(title: summary.label, width: availableWidth, choiceWidth: width)
        VStack(spacing: Layout.gap) {
            HStack(alignment: .top, spacing: Layout.horizontalGap) {
                VStack(alignment: .leading, spacing: 0) {
                    heading(summary, ticket, inline: inline)
                    if spoken {
                        HStack(spacing: 7) {
                            if voice {
                                Image(systemName: "waveform")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.86))
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                // Reserve two full lines, even for a short question.
                                spokenReply(summary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .frame(minHeight: Layout.header)
                                if resumeHeight > 0 {
                                    Text("Resume voice to confirm")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.white.opacity(0.76))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(minHeight: resumeHeight)
                                }
                            }
                            if feedback == nil {
                                HStack(spacing: 4) {
                                    if hotkeys.confirmations.decline != ConfirmationShortcuts.defaults.decline {
                                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                                    }
                                    HotkeyHintView.confirmation(hotkeys.confirmations.decline.contents)
                                }
                                .fixedSize()
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Cancel")
                                .accessibilityValue(hotkeys.confirmations.decline.title)
                            }
                        }
                        .padding(.horizontal, 13)
                        .padding(.top, Layout.gap)
                    }
                }
                .padding(.vertical, spoken ? 8 : inline ? 2 : 7)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if spoken { spokenHeight = height }
                }
                .confirmationSurface(radius: 19)
                .overlay {
                    if spoken {
                        ReviewRim(shape: RoundedRectangle(cornerRadius: 19, style: .continuous),
                                  voice: voice && keys.armed, choice: feedback?.allow)
                            .allowsHitTesting(false)
                    }
                }
                if inline {
                    decision(true, ticket, compact: true).frame(width: width)
                    decision(false, ticket, compact: true).frame(width: width)
                }
            }
            if !inline && !spoken {
                HStack(spacing: 7) {
                    decision(false, ticket, compact: false)
                    decision(true, ticket, compact: false)
                }
            }
            // Keep all first-click targets still. Commands and messages
            // always get the full slot, including on a compact card.
            if expanded, !summary.details.isEmpty {
                let controls = spoken ? spokenHeight : inline ? Layout.compact : Layout.regular
                details(summary, limit: max(1, maxHeight - controls - Layout.gap - Layout.disclosureInset))
                    .padding(.vertical, Layout.disclosureInset / 2)
                    .confirmationSurface(radius: 16)
            }
        }
        .padding(.vertical, spoken || inline ? 0 : 2)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .onAppear { icon = AgentReviewIcon.image(for: summary, prompt: prompt) }
        .environment(\.confirmationModifierFlags, keys.heldModifiers)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: expanded)
    }

    private func details(_ summary: AgentReviewSummary, limit: CGFloat) -> some View {
        ScrollView(.vertical) {
            // Neither links nor Markdown from a tool are interactive.
            Text(verbatim: summary.details)
                .font(.system(size: 13, design: prompt.kind == .command || prompt.kind == .files ? .monospaced : .default))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured = $0 }
        }
        .frame(height: min(limit, ceil(measured) + 1))
        .scrollBounceBehavior(.basedOnSize)
        .padding(.horizontal, 14)
        .foregroundStyle(.white.opacity(0.90))
        .transition(.opacity)
    }

    @ViewBuilder private func spokenReply(_ summary: AgentReviewSummary) -> some View {
        if let feedback {
            Text(feedback.allow ? "Confirmed" : "Cancelled").font(.system(size: 13, weight: .medium))
        } else if let delivery = summary.delivery {
            // The model writes only this line. Never truncate away the question
            // on narrow cards, and never turn it into a second conversation turn.
            ViewThatFits(in: .vertical) {
                if let question = delivery.question {
                    Text(verbatim: question).fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: delivery.fallback(russian: keys.reviewInRussian))
            }
            .font(.system(size: 14, weight: .semibold))
            .frame(maxHeight: max(Layout.header, min(80, maxHeight - Layout.regular - resumeHeight - Layout.disclosureInset)))
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(voice && !keys.armed ? "Listening…" : "Say “Confirm” or “Cancel”")
                .font(.system(size: 13, weight: .medium))
        }
    }

    @ViewBuilder private func target<V: View>(_ button: V, id: IslandHoverHitTargetID,
                                             enabled: Bool, action: @escaping () -> Void) -> some View {
        if let bridge, enabled {
            button.islandHoverHitTarget(bridge: bridge, id: id, context: prompt.id, action: action)
        } else { button }
    }

    @ViewBuilder private func heading(_ summary: AgentReviewSummary, _ ticket: UUID, inline: Bool) -> some View {
        let label = HStack(spacing: inline ? 5 : 7) {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
                    .frame(width: inline ? 22 : 27, height: inline ? 22 : 27)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: spoken ? summary.spokenLabel(for: prompt) : summary.label)
                    .font(.system(size: inline ? 12.5 : 13.5, weight: .medium))
                    .lineLimit(spoken && summary.delivery?.preview.isEmpty == false ? 1 : 2)
                    .minimumScaleFactor(0.9)
                    .multilineTextAlignment(.leading)
                if spoken, let delivery = summary.delivery, !delivery.preview.isEmpty {
                    Text(verbatim: delivery.preview)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !summary.details.isEmpty {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .frame(width: inline ? 14 : 22)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, inline ? 10 : 12)
        .frame(height: Layout.header)
        .contentShape(Rectangle())
        if summary.details.isEmpty {
            label
        } else {
            let toggle = {
                guard active, ticket == keys.presentation else { return }
                expanded.toggle()
            }
            let button = Button(action: toggle) { label }
                .buttonStyle(ReviewButtonStyle(focused: focus == .details))
                .focused($focus, equals: .details)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Hide details" : "Show details")
                .disabled(!active)
            target(button, id: .init(agentControl: ticket), enabled: active, action: toggle)
        }
    }

    private func decision(_ allow: Bool, _ ticket: UUID, compact: Bool) -> some View {
        let action = { keys.choose(allow, for: ticket) }
        let enabled = active && (!allow || keys.armed)
        let title = allow ? "Allow" : "Deny"
        let shortcut = (allow ? hotkeys.confirmations.accept : hotkeys.confirmations.decline).contents
        let button = Button(action: action) {
            if compact {
                ConfirmationKeyLabel(affirmative: allow, keys: shortcut,
                                     selected: feedback?.allow == allow, height: Layout.compact)
            } else if ConfirmationKeyLabel.width(shortcut) > 84 {
                ConfirmationKeyLabel(affirmative: allow, keys: shortcut,
                                     selected: feedback?.allow == allow, height: Layout.button)
            } else {
                ConfirmationLabel(title: title, contents: shortcut, selected: feedback?.allow == allow,
                                  height: Layout.button)
            }
        }
        .buttonStyle(ConfirmationButtonStyle(focused: focus == (allow ? .allow : .deny),
                                             selected: feedback?.allow == allow))
        .focused($focus, equals: allow ? .allow : .deny)
        .accessibilityLabel(title)
        .accessibilityHint(shortcut.map(\.spokenName).joined(separator: " "))
        .disabled(!enabled)
        return target(button, id: .init(approval: ticket.uuidString, affirmative: allow), enabled: enabled, action: action)
    }
}

private struct ReviewButtonStyle: ButtonStyle {
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && (nativePressed || configuration.isPressed)
        let active = enabled && hover
        let fill = Color.white.opacity(pressed ? 0.20 : active ? 0.12 : 0)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        configuration.label
            .foregroundStyle(.white)
            .background(fill, in: shape)
            .overlay {
                if enabled && focused { shape.strokeBorder(.white.opacity(0.90), lineWidth: 1.5) }
            }
            .opacity(enabled ? 1 : 0.6)
            .focusEffectDisabled()
            .onHover { hover = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: active)
    }
}

private struct ReviewRim: View {
    let shape: RoundedRectangle
    let voice: Bool
    let choice: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let moving = voice && choice == nil && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { tick in
            if choice != nil {
                shape.fill(.white.opacity(0.12))
            } else if voice {
                let angle = moving ? tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * 90 : 210
                let colors = [Color.white.opacity(0.17), Color(red: 0.62, green: 0.54, blue: 1),
                              Color(red: 0.60, green: 0.81, blue: 1), Color.white.opacity(0.17)]
                shape.strokeBorder(AngularGradient(colors: colors, center: .center, angle: .degrees(angle)), lineWidth: 1)
            } else {
                shape.strokeBorder(.white.opacity(0.18), lineWidth: 1)
            }
        }
        .accessibilityHidden(true)
    }
}
