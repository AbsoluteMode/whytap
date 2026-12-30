import SwiftUI
import WhytapCaseKit

/// The same registrations and marks as the Case drawer. A requested grant
/// always includes its requester. Manual selection has no locked agent.
struct CaseAllowlistAgents: View {
    /// Borrow the gap above the scroll view for the first row's glow.
    /// The viewport and its content grow equally, so labels and scroll limits stay put.
    struct GlowMargin: ViewModifier {
        func body(content: Content) -> some View {
            let inset: CGFloat = 6
            content
                .contentMargins(.top, inset, for: .scrollContent)
                .padding(.top, -inset)
        }
    }

    let agents: [CaseAppRegistration]
    let selectedIDs: Set<UUID>
    var requesterID: UUID? = nil
    var isEnabled = true
    let onToggle: (UUID) -> Void

    @FocusState private var focused: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ordered: [CaseAppRegistration] {
        guard let requesterID, let requester = agents.first(where: { $0.id == requesterID }) else { return agents }
        return [requester] + agents.filter { $0.id != requesterID }
    }

    var body: some View {
        let column = GridItem(.flexible(minimum: 0), spacing: 4, alignment: .top)
        LazyVGrid(columns: Array(repeating: column, count: min(4, max(1, agents.count))), spacing: 4) {
            ForEach(ordered) { app in
                let selected = selectedIDs.contains(app.id)
                if app.id == requesterID {
                    mark(app, selected: true)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: app.displayName))
                        .accessibilityValue("Requester, always included")
                        .accessibilityAddTraits(.isSelected)
                        .help("Requested Bypass and must be included")
                } else {
                    Button { onToggle(app.id) } label: {
                        mark(app, selected: selected)
                    }
                    .buttonStyle(DecisionStyle(tint: .white, chosen: false, focused: focused == app.id))
                    .focused($focused, equals: app.id)
                    .disabled(!isEnabled)
                    .accessibilityLabel(Text(verbatim: app.displayName))
                    .accessibilityValue(selected ? "Included in Bypass" : "Not included")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("case.allowlist.agent.\(app.id)")
                    .help(Text(verbatim: (selected ? "Remove " : "Include ") + app.displayName))
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selectedIDs)
    }

    private func mark(_ app: CaseAppRegistration, selected: Bool) -> some View {
        let accent = IslandCaseConnectedApps.highlight(for: app.identity).color
        let iconColor: Color = selected && CaseKnownClient(identity: app.identity) != .codex ? accent : .white
        let builtIn = app.identity == .builtInOpenCode
            && app.displayName.caseInsensitiveCompare(CaseKnownClient.builtInOpenCode.displayName) == .orderedSame
        return VStack(spacing: 2) {
            CaseAppBrandIcon(identity: app.identity, size: 23, color: iconColor)
                .frame(width: 30, height: 26)
                .shadow(color: selected ? accent.opacity(0.6) : .clear, radius: 5)
                .overlay(alignment: .bottomTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, CaseApprovalView.accent)
                            .font(.system(size: 13, weight: .semibold))
                            .background(.black, in: Circle())
                            .offset(x: 4, y: 1)
                    }
                }
            Text(verbatim: builtIn ? "Whytap" : app.displayName)
                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .opacity(selected ? 1 : 0.65)
        .padding(.top, 2)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .top)
        .contentShape(Rectangle())
    }
}

struct CaseAllowlistView: View {
    let review: CaseAllowlistReview
    let selectedIDs: Set<UUID>
    let onToggle: (UUID) -> Void
    let onChoose: (CaseApprovalOutcome) -> Void
    let isArmed: Bool
    let optionHeld: Bool
    let pendingCount: Int
    let reviewLimit: CGFloat

    @State private var contentHeight: CGFloat = 140
    @FocusState private var focusedAction: Bool?

    struct Group: Equatable {
        let project: String
        let names: [String]
    }

    /// Keep the order of the first occurrence of each project and of keys within it.
    static func groups(_ keys: [CaseAllowlistKey]) -> [Group] {
        let byProject = Dictionary(grouping: keys, by: \.project)
        var seen = Set<String>()
        return keys.compactMap { key in
            guard seen.insert(key.project).inserted else { return nil }
            return Group(project: key.project, names: byProject[key.project, default: []].map(\.name))
        }
    }

    var body: some View {
        let requester = review.agents.first { $0.id == review.requesterID }
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "key.horizontal.fill")
                        .foregroundStyle(Color(red: 0.42, green: 0.82, blue: 1))
                        .accessibilityHidden(true)
                    Text(verbatim: "\(requester?.displayName ?? "Agent") requests Bypass")
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if pendingCount > 0 {
                        Text("+\(pendingCount)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.white.opacity(0.14), in: Capsule())
                            .fixedSize()
                            .accessibilityLabel("\(pendingCount) more in queue")
                    }
                }
                Text(review.keys.count == 1
                     ? "Selected agents can use this key without asking again."
                     : "Selected agents can use these \(review.keys.count) keys without asking again.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(white: 0.76))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    CaseAllowlistAgents(agents: review.agents, selectedIDs: selectedIDs,
                                        requesterID: review.requesterID, isEnabled: isArmed, onToggle: onToggle)
                    Divider()
                    ForEach(Self.groups(review.keys), id: \.project) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: group.project)
                                .font(.system(size: 13, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                            Text(verbatim: group.names.joined(separator: ", "))
                                .font(.system(size: 12, design: .monospaced))
                                .lineSpacing(2)
                                .foregroundStyle(Color(white: 0.83))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .modifier(CaseAllowlistAgents.GlowMargin())
            .frame(height: min(reviewLimit, ceil(contentHeight) + 2))
            .scrollBounceBehavior(.basedOnSize)
            if contentHeight > reviewLimit {
                Label("Scroll to review", systemImage: "arrow.up.arrow.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(white: 0.74))
            }
            HStack(spacing: 6) {
                decision(allow: false).fixedSize()
                decision(allow: true)
            }
        }
        .padding(13)
        .foregroundStyle(.white)
        .background(Color(white: 0.095), in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.18)).allowsHitTesting(false))
        .environment(\.colorScheme, .dark)
    }

    private func decision(allow: Bool) -> some View {
        let enabled = isArmed && (!allow || selectedIDs.contains(review.requesterID))
        let key: CaseApprovalKey = allow ? .yes : .no
        let title = allow ? "Allow Bypass" : "Cancel"
        let fill = allow ? CaseApprovalView.accent : Color.white.opacity(0.11)
        return Button {
            onChoose(allow ? .allowlist(selectedIDs) : .deny)
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                HotkeyHintView.approval(key.contents, optionHeld: optionHeld && enabled)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(DecisionStyle(tint: allow ? .black : .white, chosen: false, focused: focusedAction == allow))
        .background(fill.opacity(enabled ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .focused($focusedAction, equals: allow)
        .disabled(!enabled)
        .accessibilityLabel(title + ", " + key.contents.map(\.spokenName).joined(separator: " "))
        .accessibilityIdentifier(allow ? "case.allowlist.allow" : "case.allowlist.cancel")
    }
}
