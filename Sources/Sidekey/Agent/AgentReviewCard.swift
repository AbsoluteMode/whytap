import SwiftUI

// WHY: .project-docs/decisions/2026-12-27-live-mac-review.md
/// Presentation only. The decision still addresses the original prompt and
/// its single-use ticket, never a value parsed from the display text.
struct AgentReviewSummary {
    let service: String
    let title: String
    let preview: String
    let details: String
    let accept: String
    let russian: Bool

    private static let labels = [
        "Application": "Приложение", "Control": "Элемент", "action": "Действие", "text": "Текст",
        "chat": "Чат", "chat_id": "ID чата", "channel": "Канал", "connector": "Сервис",
        "reply_to": "Ответ на сообщение", "path": "Путь", "caption": "Подпись", "id": "ID"
    ]

    init(_ prompt: PermissionPrompt, request: String?) {
        let fields = (try? JSONSerialization.jsonObject(with: Data(prompt.inputJSON.utf8)) as? [String: Any]) ?? [:]
        let ru = (request ?? prompt.title).unicodeScalars.contains { (0x0400...0x04ff).contains($0.value) }
        russian = ru
        if prompt.isComputerAction {
            let app = fields["Application"] as? String ?? ""
            let name = app.components(separatedBy: " (").first ?? ""
            service = name.isEmpty ? "Computer Use" : name
            let decision = fields["Confirmation"] as? String
            let publish = decision == "Publish"
            if decision != nil {
                title = publish ? (ru ? "Опубликовать?" : "Publish?") : (ru ? "Отправить?" : "Send?")
                accept = publish ? (ru ? "Опубликовать" : "Publish") : (ru ? "Отправить" : "Send")
            } else {
                title = fields["Control"] as? String ?? (ru ? "Разрешить действие?" : "Allow this action?")
                accept = ru ? "Разрешить" : "Allow"
            }
            var full = ApprovalFields(values: fields)
            let window = full.take(["Window"])
            let text = full.take(["Draft", "text"])
            preview = [window, text].compactMap { $0 }.joined(separator: "\n")
            if decision == "Send" || publish { full.values["Confirmation"] = nil }
            details = full.lines(labels: ru ? Self.labels : [:])
        } else {
            service = prompt.tool?.service ?? prompt.heading
            title = prompt.title.isEmpty ? prompt.verb : prompt.title
            let file = prompt.attachmentPath.map { ($0 as NSString).lastPathComponent }
            if service == "Telegram" || service == "Slack" {
                var extra = ApprovalFields(values: fields)
                let message = extra.take(["text", "message", "body", "caption", "content"])
                preview = [file, message].compactMap { $0 }.joined(separator: "\n")
                let repeatsID = ["chat", "chat_id", "chatId", "channel"].contains { key in
                    guard let value = fields[key], let address = AgentNameIndex.scalar(value) else { return false }
                    return prompt.subtitle == "ID " + address || prompt.subtitle == address
                }
                details = [repeatsID ? "" : prompt.subtitle, extra.lines(labels: ru ? Self.labels : [:])]
                    .filter { !$0.isEmpty }.joined(separator: "\n")
            } else {
                // Preserve the existing MIME, file and recipient rendering.
                preview = [prompt.subtitle, file].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
                details = [prompt.attachmentPath, prompt.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
            switch SourceToolClassifier.words(prompt.verb).first {
            case "forward": accept = ru ? "Переслать" : "Forward"
            case "reply": accept = ru ? "Ответить" : "Reply"
            case "post" where service != "Slack", "publish": accept = ru ? "Опубликовать" : "Publish"
            default: accept = ru ? "Отправить" : "Send"
            }
        }
    }
}

struct AgentReviewCard<Icon: View>: View {
    let prompt: PermissionPrompt
    let summary: AgentReviewSummary
    @ObservedObject var keys: AgentApprovalKeys
    let feedback: ApprovalFeedback.Frame?
    let maxHeight: CGFloat
    @ViewBuilder let icon: Icon
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var measured: CGFloat = 54
    @FocusState private var focus: Control?

    enum Control: Hashable { case details, allow, cancel }
    private enum Anchor { case title, details }

    private var voice: Bool { feedback?.voice ?? (keys.voiceRequestID == prompt.id && keys.prompt == prompt) }
    private var active: Bool { keys.prompt == prompt && feedback == nil }
    private var ru: Bool { summary.russian }
    private var accent: Color { voice ? Color(red: 0.76, green: 0.69, blue: 1) : Color(red: 0.48, green: 0.84, blue: 1) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }
    private var limit: CGFloat { max(42, min(252, maxHeight - (voice ? 146 : 117))) }

    var body: some View {
        let ticket = keys.presentation
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                if prompt.isComputerAction {
                    Image(systemName: "display").font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
                } else { icon }
                Text(verbatim: summary.service)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                if !summary.details.isEmpty {
                    detailToggle.fixedSize()
                }
            }
            .frame(height: 24)
            ScrollViewReader { scroll in
                ScrollView(.vertical) {
                    content
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured = $0 }
                }
                .onChange(of: expanded) { _, show in
                    // A long draft can occupy the whole viewport. Reveal
                    // the actual details and keep both decisions in place.
                    scroll.scrollTo(show ? Anchor.details : Anchor.title, anchor: .top)
                }
            }
            .frame(height: min(limit, ceil(measured) + 1))
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(measured > limit ? .visible : .hidden)
            if voice {
                HStack(spacing: 6) {
                    Image(systemName: "waveform").accessibilityHidden(true)
                    Text(voiceLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(accent)
                .opacity(keys.armed || feedback != nil ? 1 : 0.62)
            }
            HStack(spacing: 7) {
                decision(false, ticket)
                decision(true, ticket)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .foregroundStyle(.white)
        .background {
            shape.fill(Color(red: 0.081, green: 0.086, blue: 0.11).opacity(0.98))
            shape.fill(LinearGradient(colors: [accent.opacity(0.09), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay {
            AgentReviewRim(voice: voice, armed: keys.armed, choice: feedback?.allow)
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: expanded)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: measured)
    }

    private var voiceLabel: String {
        if let feedback {
            return feedback.allow ? (ru ? "Подтверждено" : "Confirmed") : (ru ? "Отменено" : "Cancelled")
        }
        return ru ? "«Подтверждаю» или «Отмена»" : "Say “Confirm” or “Cancel”"
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: summary.title)
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .id(Anchor.title)
            if !summary.preview.isEmpty {
                Text(verbatim: summary.preview)
                    .font(.system(size: 14))
                    .lineSpacing(2)
                    .foregroundStyle(Color(white: 0.93))
            }
            if expanded && !summary.details.isEmpty {
                Divider().overlay(.white.opacity(0.11)).padding(.vertical, 3).id(Anchor.details)
                Text(verbatim: summary.details)
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .foregroundStyle(Color(white: 0.8))
                    .transition(.opacity)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func target<V: View>(_ button: V, id: IslandHoverHitTargetID,
                                             enabled: Bool, action: @escaping () -> Void) -> some View {
        if let bridge, enabled {
            button.islandHoverHitTarget(bridge: bridge, id: id, context: prompt.id, action: action)
        } else { button }
    }

    private var detailToggle: some View {
        let toggle = { if active { expanded.toggle() } }
        let title = expanded ? (ru ? "Скрыть" : "Hide") : (ru ? "Детали" : "Details")
        let button = Button(action: toggle) {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color(white: 0.86))
            .padding(.horizontal, 7).frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(ReviewButtonStyle(tint: .white, fill: 0.04, focus: focus == .details))
        .focused($focus, equals: .details)
        .accessibilityValue(expanded ? (ru ? "Развёрнуто" : "Expanded") : (ru ? "Свёрнуто" : "Collapsed"))
        .disabled(!active)
        return target(button, id: .init(agentControl: keys.presentation), enabled: active, action: toggle)
    }

    private func decision(_ allow: Bool, _ ticket: UUID) -> some View {
        let action = { keys.choose(allow, for: ticket) }
        let enabled = active && (!allow || keys.armed)
        let label = allow ? summary.accept : (ru ? "Отмена" : "Cancel")
        let caps = allow ? HotkeyConfiguration.agentAccept.contents : HotkeyConfiguration.agentDecline.contents
        let chosen = feedback?.allow == allow
        let button = Button(action: action) {
            HStack(spacing: 4) {
                Text(verbatim: label)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.82)
                ViewThatFits(in: .horizontal) {
                    HotkeyHintView.approval(caps, optionHeld: keys.optionHeld).fixedSize()
                    EmptyView()
                }
            }
            .padding(.horizontal, 5)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(ReviewButtonStyle(tint: allow ? accent : .white, fill: allow ? 0.2 : 0.075,
                                       focus: focus == (allow ? .allow : .cancel), chosen: chosen))
        .focused($focus, equals: allow ? .allow : .cancel)
        .accessibilityLabel(label + ", " + caps.map(\.spokenName).joined(separator: " "))
        .disabled(!enabled)
        return target(button, id: .init(approval: ticket.uuidString, affirmative: allow), enabled: enabled, action: action)
    }
}

private struct ReviewButtonStyle: ButtonStyle {
    let tint: Color
    let fill: Double
    let focus: Bool
    var chosen = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let pressed = enabled && (nativePressed || configuration.isPressed)
        let active = enabled && hover
        configuration.label
            .background(tint.opacity(fill + (chosen || pressed ? 0.23 : active ? 0.11 : 0)), in: shape)
            .overlay(shape.strokeBorder(tint.opacity(enabled && focus ? 1 : active || chosen ? 0.62 : 0.21), lineWidth: focus ? 2 : 1))
            .opacity(enabled || chosen ? 1 : 0.46)
            .focusEffectDisabled()
            .onHover { hover = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: active)
    }
}

private struct AgentReviewRim: View {
    let voice: Bool
    let armed: Bool
    let choice: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let moving = voice && armed && choice == nil && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { tick in
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            let angle = moving ? tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * 90 : 210
            let blue = Color(red: 0.3, green: 0.74, blue: 1)
            let iris = Color(red: 0.68, green: 0.53, blue: 1)
            let colors = [blue.opacity(0.45), iris, .white.opacity(0.93), iris, blue.opacity(0.42), blue.opacity(0.45)]
            if let choice {
                shape.strokeBorder(choice ? Color.mint : Color.orange, lineWidth: 1.6)
            } else {
                shape.strokeBorder(AngularGradient(colors: colors, center: .center, angle: .degrees(angle)),
                                   lineWidth: voice ? 1.6 : 1)
                    .opacity(voice ? 0.96 : 0.66)
            }
        }
        .accessibilityHidden(true)
    }
}
