import SwiftUI

/// The two disclosures change presentation only. Only the three explicit
/// actions below send decisions to the controller of this request.
struct CaseKeyAccessCapsule: View {
    let request: CaseApprovalRequest
    let pendingCount: Int
    let isArmed: Bool
    let optionHeld: Bool
    let availableWidth: CGFloat
    let reviewLimit: CGFloat
    let deadline: Date?
    let minutes: Int
    let onChoose: (CaseApprovalOutcome) -> Void
    let onMinutesChange: (Int) -> Void
    let onEditingChange: (Bool) -> Void

    private enum Control { case disclosure, once, deny, timed, duration, set }
    private enum Detail { case command, duration }
    @State private var detail: Detail?
    @State private var validMinutes = true
    @State private var hoveringMinutes = false
    @State private var editingMinutes = false
    @State private var reviewHeight: CGFloat = 40
    @FocusState private var focus: Control?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var keys: String { request.keyNames.joined(separator: ", ") }
    private var timedEnabled: Bool {
        isArmed && validMinutes && CaseViewModel.timedApprovalRange.contains(minutes)
    }

    var body: some View {
        VStack(spacing: 6) {
            header
            if detail == .command { commandReview }
            HStack(spacing: 6) {
                decision("Allow once", control: .once, key: .yes, enabled: isArmed) { onChoose(.allow) }
                    .accessibilityHint("Option Y. Allow this command once.")
                decision("Deny", control: .deny, key: .no, enabled: isArmed) { onChoose(.deny) }
                    .accessibilityHint("Option N or Escape.")
            }
            if CaseViewModel.timedApprovalRange.contains(request.timedMinutes) {
                timedRow
                if detail == .duration { durationEditor }
            }
        }
        .padding(10)
        .foregroundStyle(.white)
        .background { EdgePanelSurface(radius: 26) }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isArmed)
    }

    private func disclosure(_ next: Detail) {
        if detail == .duration {
            // SwiftUI can remove the editor without an AppKit end-edit event.
            // Keep the last valid minutes and resume the existing shortcuts.
            validMinutes = true
            hoveringMinutes = false
            editingMinutes = false
            onEditingChange(false)
        }
        detail = detail == next ? nil : next
    }

    private func chevron(_ next: Detail) -> some View {
        Image(systemName: "chevron.down")
            .font(.system(size: next == .command ? 11 : 9, weight: .semibold))
            .rotationEffect(.degrees(detail == next ? 180 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: detail)
    }

    private var header: some View {
        Button {
            disclosure(.command)
        } label: {
            HStack(spacing: 9) {
                callerMark
                VStack(alignment: .leading, spacing: 2) {
                    (Text(verbatim: request.appName).fontWeight(.semibold)
                     + Text(" requests access").foregroundColor(.white.opacity(0.74)))
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    (Text(verbatim: request.projectName).foregroundColor(.white.opacity(0.76))
                     + Text(verbatim: keys.isEmpty ? "" : " / ").foregroundColor(.white.opacity(0.48))
                     + Text(verbatim: keys).fontWeight(.semibold))
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if pendingCount > 0 {
                    Text("+\(pendingCount)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .fixedSize()
                }
                chevron(.command)
            }
            .padding(.horizontal, 6)
            .frame(height: 39)
            .contentShape(Rectangle())
        }
        .focused($focus, equals: .disclosure)
        .buttonStyle(CapsuleControlStyle(kind: .text, focused: focus == .disclosure))
        .accessibilityLabel("\(CaseApprovalView.titleText(request)). \(CaseApprovalView.keysText(request)). \(detail == .command ? "Hide" : "Show") command")
        .accessibilityValue(pendingCount > 0 ? "\(pendingCount) more in queue" : "")
        .accessibilityIdentifier("case.approval.disclosure")
        .help(detail == .command ? "Hide command" : "Show full command")
    }

    @ViewBuilder private var callerMark: some View {
        switch request.appName {
        case "Codex": ProviderBrandIcon(assetName: "codex", size: 25, color: .white)
        case "Claude Code": ProviderBrandIcon(assetName: "claude-code", size: 25, color: .white)
        case "Cursor": ProviderBrandIcon(assetName: "cursor", size: 25, color: .white)
        default: ProviderBrandIcon(systemName: "key.horizontal", size: 25, color: .white)
        }
    }

    private var commandReview: some View {
        VStack(spacing: 5) {
            // The compact header can truncate an unusually long identity.
            // Provide the entire scope separately from the untrusted command.
            if showFullIdentity {
                ScrollView {
                    Text(verbatim: request.appName + " · " + CaseApprovalView.keysText(request))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reviewHeight = ceil($0) }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(52, reviewHeight + 1))
                .padding(.horizontal, 6)
            }
            CaseKeyCommandReview(request: request, deadline: deadline,
                                 limit: reviewLimit - (showFullIdentity ? min(52, reviewHeight + 1) + 5 : 0))
        }
    }

    private var showFullIdentity: Bool {
        let width = availableWidth - (pendingCount > 0 ? 140 : 100)
        return [request.appName + " requests access", request.projectName + " / " + keys].contains {
            ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width > width
                || $0.contains(where: { $0.isNewline })
        }
    }

    private var timedRow: some View {
        HStack(spacing: 4) {
            decision("Bypass", control: .timed, key: .timed, enabled: timedEnabled) {
                onChoose(.allowTimed(minutes: minutes))
            }
            .accessibilityLabel("Bypass. \(CaseApprovalView.timedTitle(minutes: minutes))")
            .accessibilityHint("Option A. Allow this app to use all keys in this project for the displayed duration.")
            .help("Allow access to all keys in this project for \(minutes) min")
            Spacer(minLength: 0)
            Button {
                disclosure(.duration)
            } label: {
                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        Text("All project keys · \(minutes) min").fixedSize()
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("All project keys")
                            Text("\(minutes) min")
                        }
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .fixedSize()
                    }
                    chevron(.duration)
                }
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(CapsuleControlStyle(kind: .text, focused: focus == .duration))
            .focused($focus, equals: .duration)
            .accessibilityHint("Edit duration without granting access")
            .accessibilityIdentifier("case.approval.duration")
            .help("Edit access duration")
        }
        .padding(.horizontal, 6)
    }

    private var durationEditor: some View {
        VStack(spacing: 6) {
            Divider()
            HStack(spacing: 5) {
                Text("Allow for")
                CaseApprovalMinutesField(value: minutes, onChange: onMinutesChange, onEditingChange: { editing in
                    editingMinutes = editing
                    onEditingChange(editing)
                }, onValidityChange: { validMinutes = $0 })
                .frame(width: 44, height: 30)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous).inset(by: 2)
                    let tint: Color = validMinutes ? .white : .orange
                    shape.fill(tint.opacity(validMinutes ? 0.07 : 0.24))
                        .overlay(shape.strokeBorder(tint.opacity(editingMinutes ? 0.9 : hoveringMinutes ? 0.6 : 0.32)))
                        .allowsHitTesting(false)
                }
                .onHover { hoveringMinutes = $0 }
                Text("min")
                Spacer(minLength: 0)
                Text("1–240 min").foregroundStyle(.white.opacity(0.76))
            }
            .font(.system(size: 12, weight: .medium))
            Text("Applies to all keys in this project, including pending requests, for \(minutes) min or until Whytap quits.")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.79))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                disclosure(.duration)
            } label: {
                Text("Set duration")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .contentShape(Capsule(style: .circular))
            }
            .buttonStyle(CapsuleControlStyle(kind: .secondary, focused: focus == .set))
            .focused($focus, equals: .set)
            .disabled(!validMinutes)
            .accessibilityHint("Close the editor without granting access")
        }
        .padding(.horizontal, 4)
    }

    private func decision(_ title: String, control: Control, key: CaseApprovalKey, enabled: Bool,
                          perform: @escaping () -> Void) -> some View {
        Button {
            if enabled { perform() }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
                HotkeyHintView.approval(key.contents, optionHeld: optionHeld && enabled)
                    .fixedSize()
                    .environment(\.colorScheme, control == .once ? .light : .dark)
                if control == .deny {
                    Text("/").font(.system(size: 10)).opacity(0.55)
                    HotkeyHintView(keys: [CaseApprovalKey.escape.keycap], style: .graphite, size: .compact)
                        .fixedSize()
                }
            }
            .padding(.horizontal, control == .timed ? 0 : 6)
            .frame(maxWidth: control == .timed ? nil : .infinity)
            .frame(height: control == .timed ? 30 : 33)
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(CapsuleControlStyle(kind: control == .timed ? .text : control == .once ? .primary : .secondary,
                                         focused: focus == control))
        .focused($focus, equals: control)
        .disabled(!enabled)
        .accessibilityIdentifier("case.approval.\(control)")
    }
}

struct CapsuleControlStyle: ButtonStyle {
    enum Kind { case primary, secondary, text }
    let kind: Kind
    let focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && (hovered || focused)
        let pressed = enabled && configuration.isPressed
        configuration.label
            .foregroundStyle(kind == .primary ? Color(white: 0.09) : .white)
            .background {
                switch kind {
                case .primary: Capsule(style: .circular).fill(Color(white: active ? 1 : 0.935))
                case .secondary: Capsule(style: .circular).strokeBorder(.white.opacity(active ? 0.55 : 0.2))
                case .text: EmptyView()
                }
            }
            .focusEffectDisabled()
            .overlay {
                if focused && enabled {
                    Capsule(style: .circular).inset(by: -2).strokeBorder(.white.opacity(0.9), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .opacity(!enabled ? 0.46 : pressed ? 0.66 : kind == .text && !active ? 0.88 : 1)
            .scaleEffect(reduceMotion ? 1 : pressed ? 0.975 : active && kind != .text ? 1.012 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: active)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.06), value: pressed)
            .onHover { hovered = $0 }
    }
}
