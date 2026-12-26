import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum IslandCaseVaultStyle {
    // WHY: docs/decisions/2026-10-19-case-secrets-broker.md
    static let panelHeight: CGFloat = 320
    static let horizontalPadding: CGFloat = 10
    static let topPadding: CGFloat = 8
    static let rowSpacing: CGFloat = 5
    static let inputHeight: CGFloat = 32
    static let rowHeight: CGFloat = 30
    static let childRowHeight: CGFloat = 28
    static let iconButtonSize: CGFloat = 22
    static let inputFontSize: CGFloat = 12
    static let nameFontSize: CGFloat = 11
    static let errorFontSize: CGFloat = 9
    static let descriptionFontSize: CGFloat = 9
    static let rowCornerRadius: CGFloat = 9
    static let childIndent: CGFloat = 12
}

struct IslandCaseVaultPanel: View {
    @ObservedObject var viewModel: CaseViewModel

    /// Connected app icons open access settings in place.
    static let isAccessScreenAvailable = true

    /// While searching every matching project is shown expanded.
    static func isExpanded(_ section: CaseProjectSection, expandedIDs: Set<UUID>, isSearching: Bool) -> Bool {
        isSearching || expandedIDs.contains(section.id)
    }

    var onDismiss: () -> Void = {}
    var onOpenAccessScreen: (() -> Void)?
    // Only the island supplies a binding and reserves its wing.
    var pinBinding: Binding<IslandCasePin?>?
    var shortcutState: AppState?
    private var casePin: IslandCasePin? {
        get { pinBinding?.wrappedValue }
        nonmutating set { pinBinding?.wrappedValue = newValue }
    }
    var onBusyChange: (Bool) -> Void = { _ in }
    @State private var keyDescription = ""
    @State private var includesDescription = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    enum Creation: Equatable { case project, key(UUID) }
    @State var creation: Creation? = nil
    @State private var creationError: String?
    @State private var valueDraft = ""
    @State private var nameDraft = ""
    @State private var editSecretID: UUID?
    @State private var editName = ""
    @State private var editValue = ""
    @State private var editDescription = ""
    @State private var editProjectID: UUID?
    @State private var projectNameDraft = ""
    @State private var projectDescriptionDraft = ""
    @State private var pendingDeletion: CaseProjectDeletion?
    @State private var dragState = CaseDragState()
    @State private var lastError: String?
    @StateObject private var copyFeedback = CaseCopyFeedback()
    @State private var showingAccess = false
    @State private var showingAllow = false
    @State private var allowedFeedback: UUID?
    @State private var accessAppID: UUID?
    private enum InputFocus: Hashable { case search, projectName, projectDescription, keyName, keyValue, keyDescription }
    @FocusState private var inputFocused: InputFocus?

    private let topScrollID = "case-list-top"
    private let bottomScrollID = "case-list-bottom"
    @Environment(\.islandEdgeStyle) private var edge
    @State private var isUnlocking = false
    @State private var hasTriggeredInitialUnlock = false

    var body: some View {
        Group {
            if viewModel.isUnlocked {
                if showingAllow {
                    IslandCaseAllowPanel(viewModel: viewModel, projectID: casePin?.projectID, onBack: {
                        showingAllow = false
                    }, onSaved: {
                        showingAllow = false
                        allowedFeedback = UUID()
                    })
                } else if showingAccess {
                    IslandCaseAccessPanel(viewModel: viewModel, onBack: {
                        viewModel.dismissClientSetupProblems()
                        showingAccess = false
                    }, appID: accessAppID, projectID: casePin?.projectID)
                } else if let casePin {
                    pinnedPanel(casePin)
                } else {
                    rootPanel
                }
            } else {
                if edge && casePin == nil {
                    VStack(spacing: 0) {
                        edgeHeader
                        lockedPanel
                    }
                    .preference(key: EdgeContentHeight.self, value: .init(mode: .caseVault, height: 154))
                } else {
                    lockedPanel
                }
            }
        }
        .onExitCommand {
            if showingAllow { showingAllow = false }
            else if casePin != nil { casePin = nil }
            else if !viewModel.isSystemInteractionActive { onDismiss() }
        }
        .task(id: allowedFeedback) {
            guard allowedFeedback != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            allowedFeedback = nil
        }
        .onChange(of: viewModel.query) { _, _ in pendingDeletion = nil }
        .onChange(of: showingAccess) { _, active in
            pendingDeletion = nil
            if active { casePin?.panelHeight = IslandCaseVaultStyle.panelHeight }
        }
        .onChange(of: busy, initial: true) { _, busy in onBusyChange(busy) }
        .onChange(of: casePin, initial: true) { old, new in
            if old != nil, new == nil { clearPin() }
            if new?.pending != nil { openRequestedDraft() }
        }
        .onChange(of: viewModel.isUnlocked) { _, unlocked in
            if unlocked {
                openRequestedDraft()
            } else {
                clearPin()
                casePin = nil
            }
        }
        .onDisappear {
            pendingDeletion = nil
            onBusyChange(false)
            if pinBinding != nil, casePin == nil { clearPin() }
        }
        .onAppear {
            DispatchQueue.main.async {
                if creation == nil, casePin == nil { inputFocused = .search }
            }
            // Clear any stale armed-reset state from a previous panel open so
            // the user always starts the two-step confirm fresh.
            viewModel.disarmResetVault()
            unlockIfNeededOnOpen()
        }
    }

    private var edgeHeader: some View {
        EdgeCommandHeader(title: "Case", tool: .caseVault, back: onDismiss)
            .disabled(busy || viewModel.isSystemInteractionActive)
    }

    @ViewBuilder private var rootPanel: some View {
        if edge {
            VStack(spacing: 0) {
                edgeHeader
                unlockedPanel
            }
            .transformPreference(EdgeContentHeight.self) { size in
                if busy || lastError != nil {
                    size = .init(mode: .caseVault, height: IslandCaseVaultStyle.panelHeight + EdgeCommandHeader.height)
                }
            }
        } else {
            unlockedPanel
        }
    }

    private var lockedPanel: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 6)

            if case let .needsReset(message) = viewModel.unlockState {
                Button(action: resetCase) {
                    unlockPill(title: viewModel.isResetArmed ? "Confirm reset" : "Reset Case")
                }
                .buttonStyle(CaseAccessButtonStyle(cornerRadius: 15))
                .disabled(isUnlocking)

                // Armed: describe the new vault and the encrypted file retained by reset().
                Text(viewModel.isResetArmed
                    ? "Create a new Case? The old encrypted file is kept. Click again to confirm."
                    : message)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(IslandInk.color.opacity(0.52))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 14)
            } else if case let .needsNewerApp(message) = viewModel.unlockState {
                unlockPill(title: "Update required")

                Text(message)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(IslandInk.color.opacity(0.52))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 14)
            } else {
                if isUnlocking || !hasTriggeredInitialUnlock {
                    if edge {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Opening Case…").font(.system(size: 12, weight: .semibold))
                        }
                    } else {
                        unlockPill(title: "Opening…")
                    }
                } else {
                    Button(action: unlock) {
                        unlockPill(title: "Try again")
                    }
                    .buttonStyle(CaseAccessButtonStyle(cornerRadius: 15))
                    .disabled(isUnlocking)
                }

                Text("Touch ID or your Mac password")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(IslandInk.color.opacity(edge ? 0.70 : 0.46))

                if case let .failed(message) = viewModel.unlockState {
                    Text(message)
                        .font(.system(size: IslandCaseVaultStyle.errorFontSize, weight: .medium))
                        .foregroundStyle(Color.red.opacity(0.78))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .padding(.horizontal, 14)
                }
            }

            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unlockPill(title: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.open")
                .font(.system(size: 12, weight: .semibold))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(IslandInk.color.opacity(0.94))
        .padding(.horizontal, 13)
        .frame(height: 30)
        .background(Capsule().fill(IslandInk.color.opacity(0.14)))
        .overlay(Capsule().stroke(IslandInk.color.opacity(0.20), lineWidth: 0.8))
    }

    private var busy: Bool {
        isCreatingOrEditing || editProjectID != nil || showingAccess || showingAllow || isUnlocking || pendingDeletion != nil
    }

    private var isCreatingOrEditing: Bool { creation != nil || editSecretID != nil }

    private func clearPin() {
        showingAllow = false
        allowedFeedback = nil
        showingAccess = false
        accessAppID = nil
        pendingDeletion = nil
        creation = nil
        creationError = nil
        editSecretID = nil
        editName = ""
        editValue = ""
        editDescription = ""
        nameDraft = ""
        valueDraft = ""
        keyDescription = ""
        includesDescription = false
        lastError = nil
        inputFocused = nil
        if viewModel.inputMode != .name { viewModel.abandonKeyDraft() }
    }

    private func openRequestedDraft() {
        guard viewModel.isUnlocked, let pin = casePin, let intent = pin.pending, !isCreatingOrEditing else { return }
        casePin?.pending = nil
        showingAllow = false
        guard viewModel.accessProjects.contains(where: { $0.id == pin.projectID }) else { return }
        if case let .edit(id) = intent {
            if let row = viewModel.secretRows(inProject: pin.projectID).first(where: { $0.id == id }) {
                startEditingSecret(row)
            } else {
                lastError = "Key not found"
            }
            return
        }
        guard case let .add(request) = intent, request.projectID == pin.projectID else { return }
        startAddingKey(to: request.projectID)
        keyDescription = request.description ?? ""
        includesDescription = !keyDescription.isEmpty
        nameDraft = request.name ?? ""
        if !nameDraft.isEmpty {
            do { try viewModel.submitName(nameDraft, projectID: request.projectID) }
            catch { creationError = caseErrorMessage(for: error) }
        }
    }

    /// The form and the scroll content report their intrinsic heights. Only
    /// the key list can scroll once their sum reaches the drawer limit.
    private struct PinnedHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
    }

    private var measurePinnedContent: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: PinnedHeight.self, value: proxy.size.height)
        }
    }

    @ViewBuilder
    private func pinnedPanel(_ pin: IslandCasePin) -> some View {
        if let section = viewModel.projectSections.first(where: { $0.id == pin.projectID }) {
            // A successful save stays pinned. Keep Connect reachable even with a long list of keys.
            // WHY: docs/decisions/2026-12-22-case-desktop-setup.md
            let showsAccess = !isCreatingOrEditing && !section.secrets.isEmpty
            VStack(alignment: .leading, spacing: 7) {
                VStack(alignment: .leading, spacing: 7) {
                    if let creation {
                        creationForm(creation)
                    } else if let editSecretID, let row = section.secrets.first(where: { $0.id == editSecretID }) {
                        pinnedEditor(row)
                    } else {
                        keyContext(section.id)
                            .padding(.vertical, 4)
                    }
                    if let lastError {
                        Text(lastError)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color(red: 1, green: 0.57, blue: 0.54))
                    }
                    if !isCreatingOrEditing {
                        addKeyRow(section)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(measurePinnedContent)
                if !section.secrets.isEmpty {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            ForEach(section.secrets) { row in
                                IslandCaseSecretRow(
                                    row: row, detectedInAIChat: viewModel.detectedInAIChat(row.id),
                                    isCopied: copyFeedback.copiedSecretID == row.id,
                                    canModify: !isCreatingOrEditing,
                                    onEdit: { startEditingSecret(row) },
                                    onCopy: {
                                        if runCaseAction({ try viewModel.copySecret(row.id) }) {
                                            copyFeedback.copied(row.id)
                                        }
                                    },
                                    onDelete: { runCaseAction { try viewModel.deleteSecret(row.id) } }
                                )
                            }
                        }
                        .background(measurePinnedContent)
                    }
                }
                if showsAccess {
                    accessRow.background(measurePinnedContent)
                }
            }
            .environment(\.islandCasePinID, pin.id)
            .onPreferenceChange(PinnedHeight.self) { height in
                guard height > 0, !showingAccess, casePin?.id == pin.id else { return }
                let gaps = (section.secrets.isEmpty ? 0 : 1) + (showsAccess ? 1 : 0)
                let insets = 2 * IslandCaseVaultStyle.topPadding + CGFloat(gaps) * 7
                let updated: CGFloat = min((height + insets).rounded(.up), IslandCaseVaultStyle.panelHeight)
                if casePin?.panelHeight != updated { casePin?.panelHeight = updated }
            }
            .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding)
            .padding(.vertical, IslandCaseVaultStyle.topPadding)
            .onChange(of: section.secrets.map(\.id)) { _, ids in
                if let editSecretID, !ids.contains(editSecretID) {
                    cancelSecretEdit()
                    lastError = "Key not found"
                }
            }
        } else {
            Text("Project not found")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(IslandInk.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { if casePin?.pending == nil { clearPin() } }
        }
    }

    private func pinnedEditor(_ row: CaseDisplayRow) -> some View {
        let canSave = !editName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (editName != row.displayName || !editValue.isEmpty || editDescription != row.description)
        return VStack(alignment: .leading, spacing: 6) {
            keyContext(row.projectID, editing: row.displayName)
            creationField("Key name", text: $editName, focus: .keyName)
            creationField("New value (optional)", text: $editValue, focus: .keyValue)
            creationField("Description (optional)", text: $editDescription, focus: .keyDescription)
            formActions(title: "Save Changes", enabled: canSave, cancelID: "case.edit.cancel",
                        cancel: cancelSecretEdit, submit: { saveSecretEdit(row) })
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(IslandInk.color.opacity(0.07)))
        .onSubmit { if canSave { saveSecretEdit(row) } }
        .onAppear { inputFocused = .keyValue }
    }

    private func cancelSecretEdit() {
        editSecretID = nil
        editName = ""
        editValue = ""
        editDescription = ""
        lastError = nil
    }

    private var unlockedPanel: some View {
        VStack(spacing: IslandCaseVaultStyle.rowSpacing) {
            inputBar
                .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding)
                .padding(.top, IslandCaseVaultStyle.topPadding)

            if let creation {
                creationForm(creation)
                    .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding)
            }

            if let lastError {
                Text(lastError)
                    .font(.system(size: IslandCaseVaultStyle.errorFontSize, weight: .medium))
                    .foregroundStyle(Color.red.opacity(0.78))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding + 2)
            }

            caseList
                .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding)

            if Self.isAccessScreenAvailable {
                accessRow
                    .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding)
            }
        }
        .padding(.bottom, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var inputShape: AnyShape {
        edge ? AnyShape(RoundedRectangle(cornerRadius: 9)) : AnyShape(Capsule(style: .circular))
    }

    private var inputBar: some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                if viewModel.query.isEmpty {
                    Text("Search keys and projects")
                        .font(.system(size: edge ? 11.5 : 10.5, weight: .medium))
                        .foregroundStyle(IslandInk.color.opacity(0.70))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .allowsHitTesting(false)
                }

                TextField("", text: $viewModel.query)
                    .accessibilityLabel("Search keys and projects")
                    .accessibilityIdentifier("case.search")
                    .font(.system(size: IslandCaseVaultStyle.inputFontSize, weight: .medium))
                    .textFieldStyle(.plain)
                    .foregroundStyle(IslandInk.color.opacity(0.92))
                    .padding(.horizontal, 10)
                    .focused($inputFocused, equals: .search)
            }
            .frame(height: IslandCaseVaultStyle.inputHeight)
            .modifier(CaseVaultFieldFeedback(focused: inputFocused == .search, border: inputBorderColor,
                                             fillOpacity: 0.13, invalid: lastError != nil))
            .contentShape(inputShape)
            .onTapGesture { if isEnabled { inputFocused = .search } }

            Button(action: startCreatingProject) {
                Text("+ Project")
                    .font(.system(size: IslandCaseVaultStyle.nameFontSize, weight: .semibold))
                    .foregroundStyle(IslandInk.color.opacity(0.88))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .frame(height: IslandCaseVaultStyle.inputHeight)
                    .background(inputShape.fill(IslandInk.color.opacity(0.10)))
                    .overlay(inputShape.stroke(IslandInk.color.opacity(0.14), lineWidth: 0.7))
                    .contentShape(inputShape)
            }
            .buttonStyle(CaseAccessButtonStyle(cornerRadius: edge ? 9 : IslandCaseVaultStyle.inputHeight / 2))
            .accessibilityLabel("Create project")
            .accessibilityIdentifier("case.project.create")
            .disabled(creation != nil)
        }
    }

    private var canSubmitCreation: Bool {
        switch creation {
        case .project: return !projectNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .key:
            return !nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !valueDraft.isEmpty
        case nil: return false
        }
    }

    // Keep creation above the scroll view. Only existing items use the inline edit controls.
    // WHY: docs/DESIGN.md — Case creation forms.
    private func creationForm(_ creation: Creation) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            switch creation {
            case let .key(projectID):
                keyContext(projectID)
                creationField("New key name", text: $nameDraft, focus: .keyName)
                creationField("Key value", text: $valueDraft, focus: .keyValue)
                if includesDescription {
                    creationField("Description (optional)", text: $keyDescription, focus: .keyDescription)
                }
            case .project:
                creationField("Project name", text: $projectNameDraft, focus: .projectName)
                creationField("Description (optional)", text: $projectDescriptionDraft, focus: .projectDescription)
            }

            if let creationError {
                Text(creationError)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(red: 1, green: 0.57, blue: 0.54))
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("case.creation.error")
            }

            formActions(title: creation == .project ? "Create Project" : "Add Key", enabled: canSubmitCreation,
                        cancelID: creation == .project ? "case.project.cancel" : "case.input.cancel",
                        cancel: cancelCreation, submit: submitCreation)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(IslandInk.color.opacity(0.07)))
        .onSubmit {
            if case .key = creation, valueDraft.isEmpty, inputFocused == .keyName {
                inputFocused = .keyValue
            } else {
                submitCreation()
            }
        }
        .onAppear {
            switch creation {
            case .project: inputFocused = .projectName
            case .key: inputFocused = nameDraft.isEmpty || creationError != nil ? .keyName : .keyValue
            }
        }
    }

    private func formActions(title: String, enabled: Bool, cancelID: String,
                             cancel: @escaping () -> Void, submit: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Spacer(minLength: 0)
            Button(action: cancel) {
                Text("Cancel")
                    .foregroundStyle(IslandInk.color.opacity(0.94))
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(IslandInk.color.opacity(0.10)))
                    .contentShape(Capsule())
            }
            .accessibilityIdentifier(cancelID)
            .modifier(IslandCasePinAction(action: .cancel(editSecretID), perform: cancel))

            Button(action: submit) {
                Text(title)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(minWidth: 72, minHeight: 28)
                    .background(Capsule().fill(Color(red: 0.10, green: 0.33, blue: 0.83)))
                    .contentShape(Capsule())
            }
            .modifier(IslandCasePinAction(action: .submit(editSecretID), perform: submit))
            .disabled(!enabled)
            .accessibilityIdentifier("case.creation.submit")
        }
        .font(.system(size: 12, weight: .semibold))
        .buttonStyle(CaseAccessButtonStyle(cornerRadius: 14))
    }

    private func keyContext(_ projectID: UUID, editing: String? = nil) -> some View {
        // Searching may hide the target project from the list while its form is open.
        let project = viewModel.projectSections.first { $0.id == projectID }?.name
            ?? viewModel.accessProjects.first { $0.id == projectID }?.name
        let contextName = editing
        return HStack(spacing: 6) {
            Image(systemName: "folder").accessibilityHidden(true)
            Text(project ?? "Project not found")
            if let name = contextName {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).accessibilityHidden(true)
                Text(name).fontDesign(.monospaced)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(IslandInk.color.opacity(0.92))
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 4)
    }

    private func creationField(_ title: String, text: Binding<String>, focus: InputFocus) -> some View {
        let binding = Binding(get: { text.wrappedValue }, set: {
            text.wrappedValue = $0
            creationError = nil
            if focus == .keyName, editSecretID == nil, viewModel.inputMode != .name {
                viewModel.abandonKeyDraft()
            }
            if editSecretID != nil { lastError = nil }
        })
        return ZStack(alignment: .leading) {
            if text.wrappedValue.isEmpty {
                Text(title)
                    .foregroundStyle(IslandInk.color.opacity(0.75))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            Group {
                if focus == .keyValue {
                    SecureField("", text: binding)
                } else {
                    TextField("", text: binding)
                }
            }
            .accessibilityLabel(title)
            .focused($inputFocused, equals: focus)
            .textFieldStyle(.plain)
            .foregroundStyle(IslandInk.color)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(height: IslandCaseVaultStyle.inputHeight)
        .modifier(CaseVaultFieldFeedback(focused: inputFocused == focus, border: IslandInk.color.opacity(0.40), fillOpacity: 0.08))
        .contentShape(inputShape)
        .onTapGesture { if isEnabled { inputFocused = focus } }
    }

    private var inputBorderColor: Color {
        lastError == nil ? IslandInk.color.opacity(0.18) : Color.red.opacity(0.60)
    }

    private var caseList: some View {
        let sections = viewModel.projectSections
        let searching = viewModel.isSearching
        return ScrollViewReader { proxy in
            GeometryReader { geometry in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        Color.clear.frame(height: 1).id(topScrollID)
                        if sections.isEmpty, searching || (edge && !busy) {
                            Text(searching ? "No results" : "Create a project to add your first key.")
                                .font(.system(size: 11))
                                .foregroundStyle(IslandInk.color.opacity(0.78))
                                .padding(.vertical, 12)
                        }

                        ForEach(sections) { section in
                            projectSection(
                                section,
                                isExpanded: Self.isExpanded(section, expandedIDs: viewModel.expandedProjectIDs, isSearching: searching)
                            )
                        }

                        Color.clear.frame(height: 1).id(bottomScrollID)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .edgeContentHeight(.caseVault, adding: EdgeCommandHeader.height
                        + IslandCaseVaultStyle.topPadding + IslandCaseVaultStyle.inputHeight
                        + IslandCaseVaultStyle.rowSpacing * 2 + 34 + 7)
                }
                .onChange(of: pendingDeletion?.id) { _, ticket in
                    if let ticket { proxy.scrollTo(ticket) }
                }
                .onContinuousHover { phase in
                    // Never reset here: the pointer can leave and re-enter mid-drag.
                    if case let .active(location) = phase {
                        scrollIfNeeded(
                            pointerY: location.y,
                            viewportHeight: geometry.size.height,
                            proxy: proxy
                        )
                    }
                }
                // A drag released on empty list space (or cancelled) never reaches a
                // project row's drop handler; clear it here so auto-scroll stops.
                .onDrop(of: [UTType.text], isTargeted: nil) { _ in
                    dragState.reset()
                    return false
                }
                .onDisappear { dragState.reset() }
            }
        }
    }

    @ViewBuilder
    private func projectSection(_ section: CaseProjectSection, isExpanded: Bool) -> some View {
        IslandCaseProjectRow(
            section: section,
            isExpanded: isExpanded,
            isDropTargeted: dragState.dropTargetProjectID == section.id,
            onToggle: { toggleProject(section.id) },
            onStar: {
                pendingDeletion = nil
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    _ = runCaseAction(isProjectAction: true) {
                        try viewModel.setProjectStarred(section.id, !section.isStarred)
                    }
                }
            },
            canAdd: creation == nil,
            onAdd: { startAddingKey(to: section.id) },
            onEdit: { startEditingProject(section) },
            onDelete: {
                pendingDeletion = pendingDeletion?.projectID == section.id ? nil : CaseProjectDeletion(section)
                lastError = nil
            }
        )
        .onDrop(of: [UTType.text], isTargeted: dropTargetBinding(section.id)) { _ in
            handleDrop(onProject: section.id)
        }

        if let question = pendingDeletion, question.matches(section) {
            IslandCaseProjectDeleteConfirmation(
                name: question.name, keyCount: question.count,
                onConfirm: { resolve(question, delete: true) },
                onCancel: { resolve(question, delete: false) }
            )
            .background(CaseProjectDeleteKeys { key in
                let state = shortcutState ?? .shared
                guard !state.caseApprovalActive, !state.caseKeyApprovalActive,
                      !state.hotkeyRecordingActive, state.agentAnswerCardHeight == 0,
                      state.casePin == nil else { return false }
                return resolve(question, delete: key == .yes)
            })
            .id(question.id)
        }

        if editProjectID == section.id {
            projectEditorControls(isGeneral: section.isGeneral)
        }

        if isExpanded {
            ForEach(section.secrets) { secret in
                VStack(spacing: 3) {
                    IslandCaseSecretRow(
                        row: secret, detectedInAIChat: viewModel.detectedInAIChat(secret.id),
                        isCopied: copyFeedback.copiedSecretID == secret.id,
                        canModify: pinBinding == nil || creation == nil,
                        onEdit: { startEditingSecret(secret) },
                        onCopy: {
                            // Only a copy that reached the clipboard is confirmed.
                            if runCaseAction({ try viewModel.copySecret(secret.id) }) {
                                copyFeedback.copied(secret.id)
                            }
                        },
                        onDelete: { runCaseAction { try viewModel.deleteSecret(secret.id) } }
                    )
                    .onDrag {
                        dragState.begin(secretID: secret.id, sourceProjectID: secret.projectID)
                        return NSItemProvider(object: secret.id.uuidString as NSString)
                    }
                    .onDrop(of: [UTType.text], isTargeted: nil) { _ in
                        handleDrop(onProject: secret.projectID)
                    }

                    if editSecretID == secret.id {
                        secretEditControls(secret)
                    }
                }
                .padding(.leading, IslandCaseVaultStyle.childIndent)
            }
        }
    }

    private func secretEditControls(_ row: CaseDisplayRow) -> some View {
        VStack(spacing: 4) {
            editField {
                TextField("Name", text: $editName)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            }
            editField {
                SecureField("New value", text: $editValue)
                    .font(.system(size: 9.5, weight: .medium))
                    .onSubmit { saveSecretEdit(row) }
            }
            editField {
                TextField("Description", text: $editDescription)
                    .font(.system(size: 9.5, weight: .medium))
                    .onSubmit { saveSecretEdit(row) }
            }
            editButtons(
                onSave: { saveSecretEdit(row) },
                onCancel: {
                    editSecretID = nil
                    editValue = ""
                    lastError = nil
                }
            )
        }
        .padding(.leading, 6)
    }

    private func projectEditorControls(isGeneral: Bool) -> some View {
        VStack(spacing: 4) {
            if !isGeneral {
                editField {
                    TextField("Project name", text: $projectNameDraft)
                        .font(.system(size: 9.5, weight: .medium))
                        .onSubmit(saveProjectEditor)
                }
            }
            editField {
                TextField("Description", text: $projectDescriptionDraft)
                    .font(.system(size: 9.5, weight: .medium))
                    .onSubmit(saveProjectEditor)
            }
            editButtons(
                onSave: saveProjectEditor,
                onCancel: {
                    editProjectID = nil
                    lastError = nil
                }
            )
        }
    }

    private func editField<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        CaseVaultEditField(content: content())
    }

    private func editButtons(onSave: @escaping () -> Void, onCancel: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            IslandCaseIconButton(action: Self.cancelEditAction, perform: onCancel)
            IslandCaseIconButton(action: Self.saveEditAction, perform: onSave)
        }
    }

    private static let saveEditAction = IslandCaseRowAction(
        systemImage: "checkmark",
        accessibilityIdentifier: "case.edit.save",
        accessibilityLabel: "Save"
    )

    private static let cancelEditAction = IslandCaseRowAction(
        systemImage: "xmark",
        accessibilityIdentifier: "case.edit.cancel",
        accessibilityLabel: "Cancel editing"
    )

    private var accessRow: some View {
        IslandCaseConnectedApps(registrations: viewModel.registrations, onOpenAccess: { appID in
            accessAppID = appID
            showingAccess = true
            onOpenAccessScreen?()
        }, onConnect: {
            accessAppID = nil
            showingAccess = true
            onOpenAccessScreen?()
        }, onAllow: {
            inputFocused = nil
            pendingDeletion = nil
            allowedFeedback = nil
            casePin?.panelHeight = IslandCaseVaultStyle.panelHeight
            showingAllow = true
            onOpenAccessScreen?()
        }, justAllowed: allowedFeedback != nil)
        .padding(.top, 6)
        .overlay(alignment: .top) {
            Rectangle().fill(IslandInk.color.opacity(0.10)).frame(height: 0.5)
        }
    }

    private func unlock() {
        guard !isUnlocking else { return }
        hasTriggeredInitialUnlock = true
        isUnlocking = true
        Task { @MainActor in
            defer { isUnlocking = false }
            do {
                try await viewModel.unlock()
                lastError = nil
                if casePin == nil { inputFocused = .search }
            } catch {
                lastError = nil
            }
        }
    }

    private func unlockIfNeededOnOpen() {
        guard !viewModel.isUnlocked, !hasTriggeredInitialUnlock else {
            return
        }
        unlock()
    }

    private func resetCase() {
        guard !isUnlocking else { return }
        // Two-step confirm: first press arms (button label flips to "Confirm
        // Reset"), second press executes. armResetVault() returns true when it
        // arms; false if already armed -> proceed to the actual reset.
        let justArmed = viewModel.armResetVault()
        if justArmed {
            // Armed — wait for the second press. Nothing destructive yet.
            return
        }
        do {
            try viewModel.resetVault()
        } catch {
            // Reset failed (e.g. file removal error) — keep the needsReset
            // state so the user can retry; nothing sensitive to surface.
            return
        }
        unlock()
    }

    private func submitCreation() {
        guard let creation, canSubmitCreation else { return }
        do {
            switch creation {
            case .project:
                try viewModel.createProject(name: projectNameDraft, description: projectDescriptionDraft)
            case let .key(projectID):
                // A preset is editable. Validate the current name and project
                // again on every save, even after an earlier failed value.
                try viewModel.submitName(nameDraft, projectID: projectID)
                try viewModel.submitValue(valueDraft, description: keyDescription)
                keyDescription = ""
                includesDescription = false
                valueDraft = ""
                nameDraft = ""
            }
            self.creation = nil
            creationError = nil
            inputFocused = casePin == nil ? .search : nil
        } catch {
            creationError = caseErrorMessage(for: error, isProjectAction: creation == .project)
        }
    }

    private func cancelCreation() {
        if case .key = creation {
            valueDraft = ""
            nameDraft = ""
            viewModel.cancelInput()
        }
        creation = nil
        creationError = nil
        keyDescription = ""
        includesDescription = false
        inputFocused = casePin == nil ? .search : nil
    }

    private func addKeyRow(_ section: CaseProjectSection) -> some View {
        IslandCaseAddKeyRow(projectName: section.name) { startAddingKey(to: section.id) }
    }

    private func startAddingKey(to projectID: UUID) {
        guard creation == nil, casePin == nil || casePin?.projectID == projectID else { return }
        if pinBinding != nil, casePin == nil {
            casePin = IslandCasePin(projectID: projectID, pending: .add(.init(
                projectID: projectID, name: nil, description: nil
            )))
            return
        }
        if casePin != nil {
            editSecretID = nil
            editValue = ""
            editProjectID = nil
            pendingDeletion = nil
        }
        viewModel.expandedProjectIDs.insert(projectID)
        creation = .key(projectID)
        nameDraft = ""
        valueDraft = ""
        viewModel.cancelInput()
        lastError = nil
        creationError = nil
    }

    private func startEditingSecret(_ row: CaseDisplayRow) {
        if pinBinding != nil, casePin == nil {
            guard creation == nil else { return }
            casePin = IslandCasePin(projectID: row.projectID, pending: .edit(row.id))
            return
        }
        if casePin != nil {
            creation = nil
            editProjectID = nil
            pendingDeletion = nil
            viewModel.expandedProjectIDs.insert(row.projectID)
            viewModel.cancelInput()
        }
        editSecretID = editSecretID == row.id ? nil : row.id
        editName = row.displayName
        editValue = ""
        editDescription = row.description
        lastError = nil
    }

    private func saveSecretEdit(_ row: CaseDisplayRow) {
        runCaseAction {
            if editValue.isEmpty {
                if editName != row.displayName {
                    try viewModel.renameSecret(row.id, rawName: editName)
                }
            } else {
                try viewModel.replaceSecret(row.id, rawName: editName, newValue: editValue)
            }
            if editDescription != row.description {
                try viewModel.setSecretDescription(row.id, editDescription)
            }
            editSecretID = nil
            editValue = ""
        }
    }

    private func startCreatingProject() {
        guard creation == nil else { return }
        editProjectID = nil
        creation = .project
        creationError = nil
        projectNameDraft = ""
        projectDescriptionDraft = ""
        pendingDeletion = nil
        lastError = nil
    }

    private func startEditingProject(_ section: CaseProjectSection) {
        if editProjectID == section.id {
            editProjectID = nil
            return
        }
        if creation == .project { cancelCreation() }
        editProjectID = section.id
        projectNameDraft = section.name
        projectDescriptionDraft = section.description
        pendingDeletion = nil
        lastError = nil
    }

    private func saveProjectEditor() {
        guard let projectID = editProjectID else { return }
        runCaseAction(isProjectAction: true) {
            let current = viewModel.projectSections.first { $0.id == projectID }
            if projectID != CaseProject.generalID, projectNameDraft != current?.name {
                try viewModel.renameProject(projectID, name: projectNameDraft)
            }
            if projectDescriptionDraft != current?.description {
                try viewModel.setProjectDescription(projectID, projectDescriptionDraft)
            }
            editProjectID = nil
        }
    }

    @discardableResult
    private func resolve(_ question: CaseProjectDeletion, delete: Bool) -> Bool {
        guard pendingDeletion == question, casePin == nil, !showingAccess,
              viewModel.isUnlocked, !viewModel.isSystemInteractionActive,
              viewModel.projectSections.contains(where: question.matches) else { return false }
        pendingDeletion = nil
        guard delete else { return true }
        let projectID = question.projectID
        runCaseAction {
            try viewModel.deleteProject(projectID)
            if editProjectID == projectID { editProjectID = nil }
            if creation == .key(projectID) {
                creation = nil
                creationError = nil
            }
        }
        return true
    }

    private func dropTargetBinding(_ projectID: UUID) -> Binding<Bool> {
        Binding(
            get: { dragState.dropTargetProjectID == projectID },
            set: { targeted in
                if targeted {
                    dragState.dropTargetProjectID = projectID
                } else if dragState.dropTargetProjectID == projectID {
                    dragState.dropTargetProjectID = nil
                }
            }
        )
    }

    /// Dropping a dragged key on a project header (or on one of its keys)
    /// moves the key into that project. A name clash there is refused.
    private func handleDrop(onProject projectID: UUID) -> Bool {
        let context = dragState.context
        defer { dragState.reset() }
        guard let dragContext = context, dragContext.sourceProjectID != projectID else {
            return false
        }
        runCaseAction {
            try viewModel.moveSecret(dragContext.secretID, toProject: projectID)
            viewModel.expandedProjectIDs.insert(projectID)
        }
        return true
    }

    private func scrollIfNeeded(
        pointerY: CGFloat,
        viewportHeight: CGFloat,
        proxy: ScrollViewProxy
    ) {
        let velocity = dragState.scrollVelocity(
            pointerY: pointerY,
            viewportHeight: viewportHeight
        )
        guard velocity != 0 else {
            return
        }

        withAnimation(reduceMotion ? nil : .linear(duration: 0.12)) {
            proxy.scrollTo(velocity < 0 ? topScrollID : bottomScrollID, anchor: velocity < 0 ? .top : .bottom)
        }
    }

    private func toggleProject(_ projectID: UUID) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
            if viewModel.expandedProjectIDs.contains(projectID) {
                viewModel.expandedProjectIDs.remove(projectID)
            } else {
                viewModel.expandedProjectIDs.insert(projectID)
            }
        }
    }

    /// Runs a Case action and shows its error, if any. True when it succeeded.
    @discardableResult
    private func runCaseAction(isProjectAction: Bool = false, _ action: () throws -> Void) -> Bool {
        do {
            try action()
            lastError = nil
            return true
        } catch {
            lastError = caseErrorMessage(for: error, isProjectAction: isProjectAction)
            return false
        }
    }

    private func caseErrorMessage(for error: Error, isProjectAction: Bool = false) -> String {
        switch error {
        case CaseNameValidationError.empty:
            return "Enter a name"
        case CaseNameValidationError.rawTooLong:
            return "Name is too long"
        case CaseNameValidationError.nonASCII:
            return "Only A-Z, 0-9 and separators"
        case CaseNameValidationError.normalizedTooLong:
            return "Name is too long after formatting"
        case CaseNameValidationError.leadingDigit:
            return "Key names can’t start with a digit"
        case CaseViewModelError.duplicateName:
            return isProjectAction ? "This project already exists" : "This key already exists"
        case CaseViewModelError.emptyValue:
            return "Enter a value"
        case CaseViewModelError.valueTooLong:
            return "Value is too long"
        case CaseViewModelError.invalidProjectName:
            return "Invalid project name"
        case CaseViewModelError.invalidProjectOperation:
            return "This project can’t be changed"
        case CaseViewModelError.descriptionTooLong:
            return "Description is too long"
        case CaseViewModelError.missingProject:
            return "Project not found"
        case CaseViewModelError.locked:
            return "Case is locked"
        default:
            return "Something went wrong"
        }
    }
}

/// Shared field feedback changes drawing only; bindings and submission stay with callers.
// WHY: docs/DESIGN.md — Case English copy and interaction feedback.
private struct CaseVaultFieldFeedback: ViewModifier {
    let focused: Bool
    var border: Color = IslandInk.color.opacity(0.18)
    var fillOpacity: Double = 0
    var invalid = false
    @Environment(\.islandEdgeStyle) private var edge
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        if edge && fillOpacity > 0 {
            content.modifier(EdgeEditorSurface(focused: focused, invalid: invalid))
        } else {
            content
                .background(Capsule(style: .circular).fill(IslandInk.color.opacity(fillOpacity)))
                .overlay(Capsule(style: .circular).strokeBorder(enabled && focused ? IslandInk.color.opacity(hovered ? 1 : 0.8)
                    : enabled && hovered ? IslandInk.color.opacity(0.55) : border, lineWidth: 1)
                    .allowsHitTesting(false))
                .opacity(enabled ? 1 : 0.4)
                .onHover { hovered = enabled && $0 }
                .onChange(of: enabled) { _, active in if !active { hovered = false } }
        }
    }
}

private struct CaseVaultEditField<Content: View>: View {
    let content: Content
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool

    var body: some View {
        content
            .textFieldStyle(.plain)
            .focused($focused)
            .foregroundStyle(IslandInk.color.opacity(0.90))
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Capsule().fill(IslandInk.color.opacity(0.10)))
            .modifier(CaseVaultFieldFeedback(focused: focused))
            .contentShape(Capsule())
            .onTapGesture { if isEnabled { focused = true } }
    }
}
