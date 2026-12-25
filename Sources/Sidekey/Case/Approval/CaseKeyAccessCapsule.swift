import SwiftUI

/// The command disclosure and duration editor are independent of the three
/// decision targets. None of their events can call the decision handler.
struct CaseKeyAccessCapsule: View {
    let request: CaseApprovalRequest
    let pendingCount: Int
    let isArmed: Bool
    let optionHeld: Bool
    let width: CGFloat
    let reviewLimit: CGFloat
    let deadline: Date?
    let minutes: Int
    let onChoose: (CaseApprovalOutcome) -> Void
    let onMinutesChange: (Int) -> Void
    let onEditingChange: (Bool) -> Void

    private enum Control { case disclosure, once, deny, timed }
    @State private var showsCommand = false
    @State private var validMinutes = true
    @State private var hoveringMinutes = false
    @State private var editingMinutes = false
    @State private var summaryHeight: CGFloat = 60
    @FocusState private var focus: Control?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var narrow: Bool { width < 290 }
    private var timedEnabled: Bool {
        isArmed && validMinutes && CaseViewModel.timedApprovalRange.contains(minutes)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 9) {
                header
                if !request.keyNames.isEmpty {
                    CaseApprovalScope(keys: request.keyNames, limit: min(170, max(34, reviewLimit - 88)))
                        .padding(.leading, 14)
                }
            }
            .padding(.horizontal, 16)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { summaryHeight = ceil($0) }
            if showsCommand {
                CaseKeyCommandReview(request: request, deadline: deadline, limit: reviewLimit - summaryHeight + 20)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
            }
            Divider()
                .padding(.horizontal, 11)
                .padding(.top, 8)
                .padding(.bottom, 5)
            decision("Allow once", control: .once, key: .yes, symbol: "checkmark",
                     tint: Color(red: 0.44, green: 0.89, blue: 0.73), enabled: isArmed) {
                onChoose(.allow)
            }
            .accessibilityHint("Option Y. Allow this command once.")
            if CaseViewModel.timedApprovalRange.contains(request.timedMinutes) {
                timedRow
            }
            decision("Deny", control: .deny, key: .no, symbol: "xmark",
                     tint: Color(red: 1, green: 0.56, blue: 0.55), enabled: isArmed) {
                onChoose(.deny)
            }
            .accessibilityHint("Option N. Decline this key request.")
        }
        .padding(.top, 13)
        .padding(.bottom, 8)
        .foregroundStyle(.white)
        .background { EdgePanelSurface(radius: 23) }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isArmed)
    }

    private var requester: String {
        switch request.keyNames.count {
        case 0: "\(request.appName) requests access"
        case 1: "\(request.appName) requests 1 key"
        default: "\(request.appName) requests \(request.keyNames.count) keys"
        }
    }

    private var header: some View {
        Button {
            showsCommand.toggle()
        } label: {
            HStack(spacing: 11) {
                callerMark.frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: request.projectName)
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(verbatim: requester)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.74))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if pendingCount > 0 {
                    Text("+\(pendingCount)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .fixedSize()
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .rotationEffect(.degrees(showsCommand ? 180 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showsCommand)
            }
            .padding(.trailing, 4)
            .frame(minHeight: 33)
            .contentShape(Rectangle())
        }
        .focused($focus, equals: .disclosure)
        .buttonStyle(CapsuleControlStyle(kind: .header, focused: focus == .disclosure))
        .accessibilityLabel("\(request.projectName). \(requester). \(showsCommand ? "Hide" : "Show") command")
        .accessibilityValue(pendingCount > 0 ? "\(pendingCount) more in queue" : "")
        .accessibilityIdentifier("case.approval.disclosure")
        .help(showsCommand ? "Hide command" : "Show full command")
    }

    @ViewBuilder private var callerMark: some View {
        switch request.appName {
        case "Codex": ProviderBrandIcon(assetName: "codex", size: 25, color: .white)
        case "Claude Code": ProviderBrandIcon(assetName: "claude-code", size: 25, color: .white)
        case "Cursor": ProviderBrandIcon(assetName: "cursor", size: 25, color: .white)
        default: ProviderBrandIcon(systemName: "key.horizontal", size: 25, color: .white)
        }
    }

    private var timedRow: some View {
        HStack(spacing: narrow ? 5 : 8) {
            decision("Allow all project keys", control: .timed, key: .timed, symbol: "clock",
                     tint: Color(red: 0.66, green: 0.73, blue: 0.83), enabled: timedEnabled) {
                onChoose(.allowTimed(minutes: minutes))
            }
            .accessibilityLabel("Allow all project keys for \(minutes) minutes")
            .accessibilityHint("Option A. Allow this app to use all keys in this project for the displayed duration.")
            .help("Allow all keys in this project, including pending requests, for \(minutes) min or until Whytap quits")
            HStack(spacing: 4) {
                CaseApprovalMinutesField(value: minutes, onChange: onMinutesChange, onEditingChange: { editing in
                    editingMinutes = editing
                    onEditingChange(editing)
                }, onValidityChange: { validMinutes = $0 })
                .frame(width: 36, height: 29)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous).inset(by: 1.5)
                    let tint: Color = validMinutes ? .white : .orange
                    shape.fill(tint.opacity(validMinutes ? 0.075 : 0.2))
                        .overlay(shape.strokeBorder(tint.opacity(editingMinutes ? 0.85 : hoveringMinutes ? 0.52 : 0.18)))
                        .allowsHitTesting(false)
                }
                .onHover { hoveringMinutes = $0 }
                Text("min")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize()
            }
            shortcut(.timed, enabled: timedEnabled)
                .opacity(timedEnabled ? 1 : 0.42)
                .padding(.trailing, narrow ? 12 : 20)
                .accessibilityHidden(true)
        }
    }

    private func decision(_ title: String, control: Control, key: CaseApprovalKey, symbol: String,
                          tint: Color, enabled: Bool, perform: @escaping () -> Void) -> some View {
        Button {
            if enabled { perform() }
        } label: {
            HStack(spacing: narrow ? 7 : 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: control == .timed ? .medium : .bold))
                    .foregroundStyle(tint)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(.system(size: narrow ? 11.5 : 12, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if control != .timed {
                    shortcut(key, enabled: enabled)
                }
            }
            .padding(.leading, narrow ? 12 : 20)
            .padding(.trailing, control == .timed ? 0 : narrow ? 12 : 20)
            .frame(minHeight: 29)
            .contentShape(Rectangle())
        }
        .buttonStyle(CapsuleControlStyle(kind: .row, focused: focus == control))
        .focused($focus, equals: control)
        .disabled(!enabled)
        .accessibilityIdentifier("case.approval.\(control)")
    }

    private func shortcut(_ key: CaseApprovalKey, enabled: Bool) -> some View {
        HotkeyHintView.caseAction(key.contents, optionHeld: optionHeld && enabled)
            .frame(width: 23, alignment: .trailing)
    }
}

/// Text-only shortcuts in the trailing column share the standard approval
/// contents and spoken names, without the individual keycap backgrounds.
private extension HotkeyHintView {
    static func caseAction(_ keys: [KeycapContent], optionHeld: Bool) -> some View {
        let hint = HotkeyHintView.approval(keys, optionHeld: optionHeld)
        return HStack(spacing: 3) {
            ForEach(hint.keys.indices, id: \.self) { index in
                let held = hint.highlightedCaps.contains(hint.contents[index])
                Text(verbatim: hint.keys[index])
                    .font(.system(size: 11, weight: held ? .bold : .medium))
                    .foregroundStyle(.white.opacity(held ? 1 : 0.78))
                    .background {
                        if held {
                            RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.2)).padding(-2)
                        }
                    }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hint.combinedAccessibilityLabel)
    }
}

/// One literal identifier per branch. Wrapped continuation lines stay on
/// the same branch and only the identifier list scrolls in a long request.
struct CaseApprovalScope: View {
    let keys: [String]
    let limit: CGFloat

    var body: some View {
        ViewThatFits(in: .vertical) {
            labels
            ScrollView {
                labels.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: limit)
        }
        .frame(maxWidth: .infinity, maxHeight: limit, alignment: .leading)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(keys.indices, id: \.self) { index in
                Text(verbatim: keys[index])
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 17)
                    .padding(.top, 1)
                    .frame(maxWidth: .infinity, minHeight: 17, alignment: .topLeading)
                    .background {
                        Path { path in
                            path.move(to: CGPoint(x: 0.5, y: index == 0 ? 2 : 0))
                            path.addLine(to: CGPoint(x: 0.5, y: 8.5))
                            path.addLine(to: CGPoint(x: 10, y: 8.5))
                        }
                        .stroke(.white.opacity(0.23), lineWidth: 0.8)
                        .overlay(alignment: .topLeading) {
                            if index < keys.count - 1 {
                                Rectangle().fill(.white.opacity(0.23))
                                    .frame(width: 0.8).padding(.top, 8.5).offset(x: 0.1)
                            }
                        }
                    }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct CapsuleControlStyle: ButtonStyle {
    enum Kind { case row, text, header }
    let kind: Kind
    let focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(Appearance(kind: kind, enabled: enabled, focused: focused,
                                 hovered: hovered, pressed: configuration.isPressed))
            .onHover { hovered = $0 }
    }

    struct Appearance: ViewModifier {
        let kind: Kind
        let enabled: Bool
        let focused: Bool
        let hovered: Bool
        let pressed: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var active: Bool { enabled && (hovered || focused) }
        private var down: Bool { enabled && pressed }
        var labelOpacity: Double {
            if !enabled { return 0.42 }
            if down { return 0.7 }
            return active ? 1 : 0.94
        }

        func body(content: Content) -> some View {
            content.foregroundStyle(.white)
                .opacity(labelOpacity)
                .overlay {
                    if focused && enabled {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .inset(by: 1.5).strokeBorder(.white.opacity(0.82), lineWidth: 1)
                            .padding(.horizontal, kind == .row ? 7 : 0)
                            .allowsHitTesting(false)
                    }
                }
                .offset(x: active && kind == .row && !reduceMotion ? 2 : 0, y: reduceMotion || !down ? 0 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: active)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.06), value: down)
        }
    }
}
