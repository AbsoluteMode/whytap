import SwiftUI

// WHY: .project-docs/decisions/2026-12-27-live-mac-review.md
/// Display only. A decision always addresses the original prompt and
/// its single-use ticket. Never derive an action from the visible text.
struct AgentReviewSummary {
    let label: String
    let appName: String?
    let bundleID: String?
    let details: String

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
            if let operation = args.take(["Confirmation"]), ["Send", "Publish"].contains(operation) {
                if args.values["Control"] as? String == operation { args.values["Control"] = nil }
                let destination = [operation, args.take(["Window"])].compactMap { $0 }.joined(separator: " · ")
                let draft = args.take(["Draft"]) ?? ""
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
    let feedback: ApprovalFeedback.Frame?
    let maxHeight: CGFloat
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var measured: CGFloat = 40
    @State private var icon: NSImage?
    @FocusState private var focus: Control?

    private enum Control: Hashable { case details, allow, deny }
    private enum Layout {
        static let header: CGFloat = 34
        static let button: CGFloat = 32
        static let gap: CGFloat = 6
        static let top: CGFloat = 8
        static let inset: CGFloat = 10
        static let bottom: CGFloat = 14
        static let controls = top + header + gap + button + inset
    }

    private var voice: Bool { feedback?.voice ?? (keys.voiceRequestID == prompt.id && keys.prompt == prompt) }
    private var active: Bool { keys.prompt == prompt && feedback == nil }
    private var limit: CGFloat { max(1, min(300, maxHeight - Layout.controls - Layout.bottom)) }

    var body: some View {
        let ticket = keys.presentation
        let summary = AgentReviewSummary(prompt)
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            // Keep both rows still during disclosure and keyboard feedback.
            VStack(spacing: Layout.gap) {
                heading(summary, ticket)
                HStack(spacing: 8) {
                    decision(false, ticket)
                    decision(true, ticket)
                }
            }
            .padding(.top, Layout.top)
            .padding([.horizontal, .bottom], Layout.inset)
            .onAppear { icon = AgentReviewIcon.image(for: summary, prompt: prompt) }
            if expanded && !summary.details.isEmpty {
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
                .padding(.horizontal, 15)
                .padding(.bottom, Layout.bottom)
                .foregroundStyle(Color(white: 0.85))
                .transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .background(shape.fill(Color(red: 0.085, green: 0.086, blue: 0.105)))
        .overlay {
            ReviewRim(shape: shape, voice: voice && keys.armed, choice: feedback?.allow)
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: expanded)
    }

    @ViewBuilder private func target<V: View>(_ button: V, id: IslandHoverHitTargetID,
                                             enabled: Bool, action: @escaping () -> Void) -> some View {
        if let bridge, enabled {
            button.islandHoverHitTarget(bridge: bridge, id: id, context: prompt.id, action: action)
        } else { button }
    }

    @ViewBuilder private func heading(_ summary: AgentReviewSummary, _ ticket: UUID) -> some View {
        let label = HStack(spacing: 7) {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
                    .frame(width: 27, height: 27)
                    .accessibilityHidden(true)
            }
            Text(verbatim: summary.label)
                .font(.system(size: 13.5, weight: .medium))
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !summary.details.isEmpty {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 3)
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
                .buttonStyle(ReviewButtonStyle(kind: .heading, focused: focus == .details))
                .focused($focus, equals: .details)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Hide details" : "Show details")
                .disabled(!active)
            target(button, id: .init(agentControl: ticket), enabled: active, action: toggle)
        }
    }

    private func decision(_ allow: Bool, _ ticket: UUID) -> some View {
        let action = { keys.choose(allow, for: ticket) }
        let enabled = active && (!allow || keys.armed)
        let label = ReviewDecisionLabel(allow: allow, optionHeld: enabled && keys.optionHeld)
        let button = Button(action: action) {
            label
                .frame(maxWidth: .infinity)
                .frame(height: Layout.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(ReviewButtonStyle(kind: allow ? .allow : .deny, focused: focus == (allow ? .allow : .deny),
                                       chosen: feedback?.allow == allow))
        .focused($focus, equals: allow ? .allow : .deny)
        .accessibilityLabel(label.title)
        .accessibilityHint(label.shortcut.map(\.spokenName).joined(separator: " "))
        .disabled(!enabled)
        return target(button, id: .init(approval: ticket.uuidString, affirmative: allow), enabled: enabled, action: action)
    }
}

struct ReviewDecisionLabel: View {
    let allow: Bool
    let optionHeld: Bool

    var title: String { allow ? "Allow" : "Deny" }
    var shortcut: [KeycapContent] {
        allow ? HotkeyConfiguration.agentAccept.contents : HotkeyConfiguration.agentDecline.contents
    }

    var hint: HotkeyHintView {
        var hint = HotkeyHintView(contents: shortcut, style: .flat, size: .regular)
        if optionHeld {
            hint.highlightedCaps = [.text(HotkeyGlyph.option)]
            hint.highlightColor = .white
        }
        return hint
    }

    var body: some View {
        HStack(spacing: 9) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .semibold))
            hint
                .environment(\.colorScheme, allow ? .light : .dark)
                .accessibilityHidden(true)
        }
        .fixedSize()
    }
}

private struct ReviewButtonStyle: ButtonStyle {
    enum Kind { case heading, allow, deny }
    let kind: Kind
    let focused: Bool
    var chosen = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoverX: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && (nativePressed || configuration.isPressed)
        let active = enabled && hoverX != nil
        let primary = kind == .allow
        let leading: CGFloat = kind == .deny ? 16 : 10
        let trailing: CGFloat = primary ? 16 : 10
        let shape = UnevenRoundedRectangle(topLeadingRadius: leading, bottomLeadingRadius: leading,
                                            bottomTrailingRadius: trailing, topTrailingRadius: trailing)
        configuration.label
            .foregroundStyle(primary ? Color(red: 0.09, green: 0.08, blue: 0.18) : .white)
            .background {
                if kind == .heading {
                    shape.fill(.white.opacity(pressed ? 0.24 : active ? 0.17 : 0))
                } else {
                    ReviewButtonSurface(shape: shape, primary: primary, hover: active, pressed: pressed,
                                        reflectionX: active && !reduceMotion ? hoverX : nil)
                }
            }
            .overlay {
                if enabled && focused {
                    shape.strokeBorder(primary ? Color(red: 0.28, green: 0.22, blue: 0.74) : .cyan, lineWidth: 2)
                }
            }
            .compositingGroup()
            .opacity(enabled || chosen ? 1 : 0.48)
            .focusEffectDisabled()
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoverX = enabled && !reduceMotion && kind != .heading ? point.x.rounded() : 0
                case .ended:
                    hoverX = nil
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: active)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.07), value: pressed)
    }
}

private struct ReviewButtonSurface: View {
    let shape: UnevenRoundedRectangle
    let primary: Bool
    let hover: Bool
    let pressed: Bool
    let reflectionX: CGFloat?

    var body: some View {
        let colors = primary
            ? [Color(red: 0.76, green: 0.89, blue: 1), Color(red: 0.87, green: 0.86, blue: 1),
               Color(red: 0.80, green: 0.72, blue: 1)]
            : [Color(red: 0.23, green: 0.24, blue: 0.30), Color(red: 0.17, green: 0.17, blue: 0.22),
               Color(red: 0.19, green: 0.18, blue: 0.25)]
        let light = primary ? Color.white : Color(red: 0.52, green: 0.61, blue: 1)
        shape.fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .overlay {
                shape.fill(LinearGradient(colors: [.white.opacity(pressed ? 0.04 : hover ? 0.22 : 0.13),
                                                   .clear, .black.opacity(pressed ? 0.28 : 0.08)],
                                          startPoint: pressed ? .bottom : .top, endPoint: pressed ? .top : .bottom))
            }
            .overlay {
                shape.fill(light.opacity(hover && !pressed ? 0.09 : 0))
            }
            .overlay {
                // The light follows the pointer. The keys and their hit areas never move.
                if let reflectionX, !pressed {
                    RadialGradient(colors: [light.opacity(primary ? 0.6 : 0.16), .clear],
                                   center: .center, startRadius: 0, endRadius: 47)
                        .frame(width: 94, height: 94)
                        .position(x: reflectionX, y: -10)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: .black.opacity(pressed ? 0 : 0.18), radius: 1.5, y: 1.5)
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
            if let choice {
                shape.strokeBorder(choice ? Color.mint : Color.orange, lineWidth: 1.5)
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
