import SwiftUI

/// The per-key exception is additive. Project access and the default mode are
/// edited separately. No values are read or retained by this picker.
struct CaseBypassDraft: Equatable {
    var keys: Set<CaseKeyGrant> = []
    var agents: Set<UUID> = []
    var query = ""
    var selectedOnly = false

    var canSave: Bool { !keys.isEmpty && !agents.isEmpty }

    mutating func toggle(_ key: CaseKeyGrant) {
        if !keys.insert(key).inserted { keys.remove(key) }
        if keys.isEmpty { selectedOnly = false }
    }

    mutating func toggleAgent(_ id: UUID) {
        if !agents.insert(id).inserted { agents.remove(id) }
    }

    func sections(in sections: [CaseProjectSection], pinned: UUID?) -> [CaseProjectSection] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var groups = sections.compactMap { section -> CaseProjectSection? in
            var visible = section
            let all = term.isEmpty || section.name.localizedStandardContains(term)
            visible.secrets = section.secrets.filter { row in
                (!selectedOnly || keys.contains(CaseKeyGrant(projectID: section.id, secretID: row.id)))
                    && (all || row.displayName.localizedStandardContains(term) || row.description.localizedStandardContains(term))
            }
            return visible.secrets.isEmpty ? nil : visible
        }
        if let pinned, let i = groups.firstIndex(where: { $0.id == pinned }) {
            groups.insert(groups.remove(at: i), at: 0)
        }
        return groups
    }
}

struct IslandCaseAllowPanel: View {
    @ObservedObject var viewModel: CaseViewModel
    let projectID: UUID?
    let onBack: () -> Void
    let onSaved: () -> Void
    @State var draft = CaseBypassDraft()
    @State private var revision: UInt64?
    @State private var error: String?
    @State private var collapsed: Set<UUID> = []
    @State private var searchHovered = false
    @FocusState private var saveFocused: Bool

    private var agentCount: String { draft.agents.count == 1 ? "1 agent" : "\(draft.agents.count) agents" }
    private var keyCount: String { draft.keys.count == 1 ? "1 key" : "\(draft.keys.count) keys" }
    private let accent = Color(red: 0.38, green: 0.71, blue: 1)

    var body: some View {
        VStack(spacing: 6) {
            header
            if viewModel.registrations.isEmpty {
                message("Connect an agent in Case first.")
            } else {
                agents
                search
                keyList
                footer
            }
        }
        .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding)
        .padding(.top, IslandCaseVaultStyle.topPadding)
        .padding(.bottom, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
        .onAppear { revision = viewModel.allowlistRevision }
        .onChange(of: viewModel.allowlistRevision) { _, value in
            guard let revision, revision != value else { return }
            draft = CaseBypassDraft()
            self.revision = value
            error = "Case changed. Select again."
        }
        .onChange(of: draft.query) { _, _ in collapsed = [] }
        .onChange(of: draft.selectedOnly) { _, _ in collapsed = [] }
        .onChange(of: draft) { _, _ in
            if draft.canSave { error = nil }
            viewModel.allowlistInteraction()
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            IslandHoverBackButton(destination: "case:allow", accessibilityLabel: "Back to keys", action: onBack)
                .accessibilityIdentifier("case.allow.back")
            Text("Allow").font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            if !draft.keys.isEmpty {
                Button {
                    draft.selectedOnly.toggle()
                    draft.query = ""
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: draft.selectedOnly ? "line.3.horizontal.decrease.circle.fill" : "checkmark.circle")
                        Text(draft.selectedOnly ? "Show all" : "\(draft.keys.count) selected")
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .caseActionInk()
                    .padding(.horizontal, 8)
                    .frame(height: 23)
                    .background(accent.opacity(draft.selectedOnly ? 0.23 : 0.11), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(CaseAccessButtonStyle())
                .accessibilityIdentifier("case.allow.review")
                .help(draft.selectedOnly ? "Show all keys" : "Review selected keys")
            }
        }
        .frame(height: 24)
    }

    private var agents: some View {
        let picker = CaseAllowlistAgents(agents: viewModel.registrations, selectedIDs: draft.agents) {
            draft.toggleAgent($0)
        }
        return ScrollView { picker }
            .modifier(CaseAllowlistAgents.GlowMargin())
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: viewModel.registrations.count > 4 ? 87 : 58)
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.58))
            TextField("Search keys and projects", text: $draft.query)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel("Search keys and projects")
                .accessibilityIdentifier("case.allow.search")
            if !draft.query.isEmpty {
                Button { draft.query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .caseActionInk(rest: 0.75)
                        .frame(width: 21, height: 21).contentShape(Rectangle())
                }
                .buttonStyle(CaseAccessButtonStyle())
                .accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.leading, 9).padding(.trailing, 4)
        .frame(height: 27)
        .background(.white.opacity(searchHovered ? 0.15 : 0.09), in: RoundedRectangle(cornerRadius: 8))
        .onHover { searchHovered = $0 }
    }

    private var keyList: some View {
        let groups = draft.sections(in: viewModel.allowlistSections, pinned: projectID)
        return Group {
            if groups.isEmpty {
                message(draft.query.isEmpty ? "No keys in Case" : "No matching keys")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(groups) { group in
                            let open = !collapsed.contains(group.id)
                            Button {
                                if open { collapsed.insert(group.id) } else { collapsed.remove(group.id) }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                                        .rotationEffect(.degrees(open ? 90 : 0))
                                        .foregroundStyle(.white)
                                        .caseActionInk(rest: 0.7)
                                        .frame(width: 12)
                                    Text(verbatim: group.name).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    Text("\(group.secrets.count)").monospacedDigit()
                                }
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.76))
                                .padding(.horizontal, 7)
                                .frame(height: 23)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(CaseAccessButtonStyle())
                            .accessibilityLabel(Text(verbatim: group.name))
                            .accessibilityValue(open ? "Expanded" : "Collapsed")
                            if open {
                                ForEach(group.secrets) { row in keyRow(row, project: group.name) }
                            }
                        }
                    }
                }
                .id(draft.selectedOnly ? "selected" : draft.query)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func keyRow(_ row: CaseDisplayRow, project: String) -> some View {
        let key = CaseKeyGrant(projectID: row.projectID, secretID: row.id)
        let selected = draft.keys.contains(key)
        let saved = viewModel.agentsWithKeyBypass(for: key)
        let selection = selected ? "Selected" : "Not selected"
        let access = "Key Bypass for " + saved.map(\.displayName).joined(separator: ", ")
        return Button { draft.toggle(key) } label: {
            HStack(spacing: 7) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(selected ? accent : .white)
                    .caseActionInk(rest: selected ? 0.82 : 0.48)
                Text(verbatim: row.displayName)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.86))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !saved.isEmpty {
                    savedAgents(saved)
                        .help(Text(verbatim: access))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(minHeight: 26)
            .background(accent.opacity(selected ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(CaseAccessButtonStyle())
        .accessibilityLabel(Text(verbatim: "\(project), \(row.displayName)"))
        .accessibilityValue(Text(verbatim: saved.isEmpty ? selection : "\(selection). \(access)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("case.allow.key.\(row.id)")
    }

    private func savedAgents(_ agents: [CaseAppRegistration]) -> some View {
        // Keep room for the full key name even with extra custom registrations.
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(Array(stride(from: 0, to: agents.count, by: 4)), id: \.self) { start in
                HStack(spacing: 5) {
                    ForEach(agents.dropFirst(start).prefix(4)) { app in
                        CaseAppBrandIcon(identity: app.identity, size: 14)
                    }
                }
            }
        }
        .fixedSize()
        .opacity(0.8)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let error {
                Text(error).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(2)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(keyCount) · \(agentCount)")
                        .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    Text("No prompts for these keys")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.65))
                }
                .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Button(action: save) {
                Text("Allow Bypass")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 13)
                    .frame(height: 29)
                    .background(CaseApprovalView.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(DecisionStyle(tint: .black, chosen: false, focused: saveFocused))
            .clipShape(Capsule())
            .focused($saveFocused)
            .opacity(draft.canSave && revision == viewModel.allowlistRevision ? 1 : 0.43)
            .fixedSize()
            .disabled(!draft.canSave || revision != viewModel.allowlistRevision)
            .accessibilityIdentifier("case.allow.save")
        }
        .padding(.top, 5)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.11)).frame(height: 0.5) }
    }

    private func save() {
        guard draft.canSave, let revision else { return }
        do {
            try viewModel.allowBypass(keys: draft.keys, agents: draft.agents, revision: revision)
            onSaved()
        } catch CaseVaultService.AllowlistError.changed {
            draft = CaseBypassDraft()
            self.revision = viewModel.allowlistRevision
            error = "Case changed. Select again."
        } catch {
            self.error = "Couldn’t save. Try again."
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.66))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
