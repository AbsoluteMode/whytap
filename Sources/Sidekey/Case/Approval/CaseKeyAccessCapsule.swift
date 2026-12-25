import SwiftUI

/// Only the three explicit actions send decisions. The header opens the
/// command and the numeric field edits the temporary grant duration.
struct CaseKeyAccessCapsule: View {
    let request: CaseApprovalRequest
    let pendingCount: Int
    let isArmed: Bool
    let optionHeld: Bool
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
    @State private var headerHeight: CGFloat = 39
    @FocusState private var focus: Control?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var timedEnabled: Bool {
        isArmed && validMinutes && CaseViewModel.timedApprovalRange.contains(minutes)
    }

    var body: some View {
        VStack(spacing: 6) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = ceil($0) }
            if showsCommand {
                CaseKeyCommandReview(request: request, deadline: deadline,
                                     limit: reviewLimit - max(0, headerHeight - 39))
            }
            HStack(spacing: 6) {
                decision("Allow once", control: .once, key: .yes, enabled: isArmed) { onChoose(.allow) }
                    .accessibilityHint("Option Y. Allow this command once.")
                decision("Deny", control: .deny, key: .no, enabled: isArmed) { onChoose(.deny) }
                    .accessibilityHint("Option N or Escape.")
            }
            if CaseViewModel.timedApprovalRange.contains(request.timedMinutes) {
                timedRow
            }
        }
        .padding(10)
        .foregroundStyle(.white)
        .background { EdgePanelSurface(radius: 26) }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isArmed)
    }

    private var header: some View {
        Button {
            showsCommand.toggle()
        } label: {
            HStack(alignment: .top, spacing: 9) {
                callerMark.frame(height: 35)
                VStack(alignment: .leading, spacing: 2) {
                    (Text(verbatim: request.appName).fontWeight(.semibold)
                     + Text(" requests access").foregroundColor(.white.opacity(0.74)))
                        .font(.system(size: 12, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    CaseApprovalScope(project: request.projectName, keys: request.keyNames,
                                      limit: min(216, max(48, reviewLimit - 48)))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if pendingCount > 0 {
                    Text("+\(pendingCount)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .fixedSize()
                        .frame(height: 35)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(showsCommand ? 180 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: showsCommand)
                    .frame(height: 35)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 39)
            .contentShape(Rectangle())
        }
        .focused($focus, equals: .disclosure)
        .buttonStyle(CapsuleControlStyle(kind: .header, focused: focus == .disclosure))
        .accessibilityLabel("\(CaseApprovalView.titleText(request)). \(CaseApprovalView.keysText(request)). \(showsCommand ? "Hide" : "Show") command")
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
        HStack(spacing: 6) {
            decision("Bypass project", control: .timed, key: .timed, enabled: timedEnabled) {
                onChoose(.allowTimed(minutes: minutes))
            }
            .accessibilityLabel("Bypass project. \(CaseApprovalView.timedTitle(minutes: minutes))")
            .accessibilityHint("Option A. Allow this app to use all keys in this project for the displayed duration.")
            .help("Allow all keys in this project, including pending requests, for \(minutes) min or until Whytap quits")
            HStack(spacing: 4) {
                CaseApprovalMinutesField(value: minutes, onChange: onMinutesChange, onEditingChange: { editing in
                    editingMinutes = editing
                    onEditingChange(editing)
                }, onValidityChange: { validMinutes = $0 })
                .frame(width: 46, height: 30)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous).inset(by: 1)
                    let tint: Color = validMinutes ? .white : .orange
                    shape.fill(tint.opacity(validMinutes ? 0.075 : 0.2))
                        .overlay(shape.strokeBorder(tint.opacity(editingMinutes ? 0.85 : hoveringMinutes ? 0.52 : 0.18)))
                        .allowsHitTesting(false)
                }
                .onHover { hoveringMinutes = $0 }
                Text("min")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize()
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func decision(_ title: String, control: Control, key: CaseApprovalKey, enabled: Bool,
                          perform: @escaping () -> Void) -> some View {
        Button {
            if enabled { perform() }
        } label: {
            CaseKeyDecisionLabel(title: title, key: key, optionHeld: optionHeld && enabled)
        }
        .buttonStyle(CapsuleControlStyle(kind: control == .timed ? .timed : control == .once ? .primary : .secondary,
                                         focused: focus == control))
        .focused($focus, equals: control)
        .disabled(!enabled)
        .accessibilityIdentifier("case.approval.\(control)")
    }
}

/// The label and its shortcut share one target. The visual capsule is
/// narrower than the target so short actions stay compact on wider islands.
struct CaseKeyDecisionLabel: View {
    let title: String
    let key: CaseApprovalKey
    let optionHeld: Bool

    var body: some View {
        VStack(spacing: 1) {
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: .medium))
                .fixedSize()
            HStack(spacing: 4) {
                HotkeyHintView.approval(key.contents, optionHeld: optionHeld)
                if key == .no {
                    Text("/").font(.system(size: 9)).opacity(0.62)
                    HotkeyHintView(keys: [CaseApprovalKey.escape.keycap], style: .graphite, size: .compact)
                }
            }
            .fixedSize()
            .opacity(optionHeld ? 1 : 0.83)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 39)
        .contentShape(Capsule(style: .circular))
    }
}

/// Measure the actual header column left by the icon, queue count and
/// disclosure. Long identifiers wrap at the available width without elision.
struct CaseApprovalScope: View {
    let project: String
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
        .font(.system(size: 13, weight: .medium))
        .lineLimit(nil)
    }

    private var labels: some View {
        ViewThatFits(in: .horizontal) {
            if let key = keys.first, keys.count == 1 {
                (Text(verbatim: project).foregroundColor(.white.opacity(0.76))
                 + Text(" / ").foregroundColor(.white.opacity(0.48))
                 + Text(verbatim: key).fontWeight(.semibold))
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: project)
                    .foregroundStyle(.white.opacity(0.76))
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(keys.indices, id: \.self) { index in
                        Text(verbatim: keys[index])
                            .fontWeight(.semibold)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct CapsuleControlStyle: ButtonStyle {
    enum Kind { case primary, secondary, timed, text, header }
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
            if down { return 0.74 }
            if active { return 1 }
            return kind == .header ? 0.95 : 0.84
        }

        var fillOpacity: Double {
            guard kind == .primary || kind == .secondary else { return 0 }
            let rest = kind == .primary ? 0.095 : 0.062
            guard enabled else { return rest * 0.5 }
            return rest + (down ? 0.12 : active ? 0.065 : 0)
        }

        func body(content: Content) -> some View {
            content.foregroundStyle(.white)
                .opacity(labelOpacity)
                .background {
                    Capsule(style: .circular).fill(.white.opacity(fillOpacity))
                        .frame(maxWidth: 108)
                }
                .focusEffectDisabled()
                .overlay {
                    if focused && enabled {
                        if kind == .header {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .inset(by: -2).strokeBorder(.white.opacity(0.82), lineWidth: 1)
                                .allowsHitTesting(false)
                        } else {
                            Capsule(style: .circular).inset(by: -2)
                                .strokeBorder(.white.opacity(0.82), lineWidth: 1)
                                .frame(maxWidth: 108)
                                .allowsHitTesting(false)
                        }
                    }
                }
                .offset(y: reduceMotion || !down ? 0 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: active)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.06), value: down)
        }
    }
}
