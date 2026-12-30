import AppKit
import SwiftUI

enum APIAndModelsSection: String, CaseIterable {
    case keys = "API keys", models = "Models", costs = "Costs", hints = "API hints"
}

/// Four sections in one Keys & models surface. One model menu
/// per feature row: a provider is never picked on its own, only through the
/// model it serves.
@MainActor
struct APIAndModelsView: View {
    @ObservedObject var viewModel: APIAndModelsViewModel
    @Binding var focusedFeature: AIFeature?

    private struct KeyNotice: Identifiable {
        let id = UUID()
        let accepted: Bool
        var failureText = "Key not accepted"
    }
    @State private var keyNotice: KeyNotice?
    /// The shared download in the app; a fixed state in review renders.
    private let onDeviceModel: OnDeviceSpeechModelController
    @State private var activeSheet: ActiveSheet?
    @State private var highlighted: Set<AIFeature> = []
    @State private var expandedGroup: String?
    /// The per-feature model menus under the shared Speech and LLM rows.
    @State private var showAdvanced: Bool
    /// A shared pick waiting for the answer about custom per-feature models.
    @State private var pendingShared: PendingShared?
    @State private var section: APIAndModelsSection
    @StateObject private var usage: AIUsageCostsViewModel
    @FocusState private var focusedGroup: String?
    @FocusState private var focusedAdvanced: Bool
    @FocusState private var focusedSection: APIAndModelsSection?
    /// Bumped by "Show": the scroll reader then finds the features with no model.
    @State private var showUnsetTick = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(viewModel: APIAndModelsViewModel, focusedFeature: Binding<AIFeature?>,
         initiallyExpandedGroup: String? = nil, initialSection: APIAndModelsSection = .models,
         usageStore: AIUsageStore? = nil, usageModel: AIUsageCostsViewModel? = nil,
         initialKeyResult: Bool? = nil, onDeviceModel: OnDeviceSpeechModelController = .shared) {
        self.viewModel = viewModel
        self.onDeviceModel = onDeviceModel
        self._keyNotice = State(initialValue: initialKeyResult.map { KeyNotice(accepted: $0) })
        self._focusedFeature = focusedFeature
        self._expandedGroup = State(initialValue: initiallyExpandedGroup)
        // LLM exceptions stay collapsed on ordinary visits. Keep the existing
        // entry points for a deep link and for unresolved speech routes.
        self._showAdvanced = State(initialValue: initiallyExpandedGroup != nil
                                   || viewModel.sharedRow(.speech)?.isMixed == true)
        self._section = State(initialValue: initialSection)
        self._usage = StateObject(wrappedValue: usageModel ?? AIUsageCostsViewModel(store: usageStore ?? .shared))
    }

    private struct PendingShared: Identifiable {
        let kind: SharedModelKind
        let account: ProviderAccount
        let model: String
        let custom: [AIFeature]
        var id: String { "\(kind.rawValue)|\(account.storageID)|\(model)" }
    }

    /// Explicit model selection can still use a sheet. Key setup always opens
    /// the same minimal provider form in API keys.
    private enum ActiveSheet: Equatable {
        case otherModel(AIFeature)
    }

    private enum PresentedSheet: Identifiable {
        case otherModel(AIFeature)
        case assign(AssignProposal)

        var id: String {
            switch self {
            case .otherModel(let feature): return "otherModel.\(feature.rawValue)"
            case .assign: return "assign"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            sectionTabs
            Rectangle().fill(MacSettingsTheme.sep).frame(height: 0.5)
            ScrollViewReader { scroller in
                Group {
                    switch section {
                    case .keys, .models:
                        ScrollView {
                            VStack(alignment: .leading, spacing: 22) {
                                if section == .keys {
                                    // Where its model can run (Apple Silicon).
                                    if OnDeviceSpeechModelStore.isSupportedHost { onDeviceBlock }
                                    keysBlock
                                } else {
                                    modelsBlock
                                }
                            }
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    case .costs:
                        AIUsageCostsView(model: usage)
                    case .hints:
                        APIHintsView(onAddKey: showKeySetup,
                                     onClose: { section = .models }, embedded: true)
                    }
                }
            .onChange(of: focusedFeature) { _, feature in
                if let feature { focus(feature, scroller: scroller) }
            }
            .onChange(of: showUnsetTick) { _, _ in
                var unset = viewModel.rows.filter { $0.status == .notSet }.map(\.feature)
                if !viewModel.audioTranslate.isActive { unset.append(.subtitlesAudio) }
                if let first = unset.first { highlight(Set(unset), scrollTo: first, scroller: scroller) }
            }
            .task {
                if let feature = focusedFeature { focus(feature, scroller: scroller) }
                await viewModel.onAppear()
            }
            }
        }
        .background(MacSettingsTheme.bgCard)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(MacSettingsTheme.sepStrong, lineWidth: 0.5) }
        .overlay(alignment: .bottom) {
            if let keyNotice {
                ProviderKeySaveNotice(accepted: keyNotice.accepted, failureText: keyNotice.failureText).padding(.bottom, 16)
            }
        }
        .task(id: keyNotice?.id) {
            guard let keyNotice else { return }
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                                 userInfo: [.announcement: keyNotice.accepted ? "Key accepted" : keyNotice.failureText,
                                            .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self.keyNotice = nil
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .sheet(item: presentedSheet) { sheet in
            switch sheet {
            case .otherModel(let feature):
                OtherModelSheet(
                    feature: feature,
                    accounts: viewModel.sections(for: feature).map { ($0.account, $0.title) }
                ) { account, model in
                    activeSheet = nil
                    Task { await viewModel.select(model: model, account: account, for: feature) }
                } onCancel: { activeSheet = nil }
            case .assign(let proposal):
                AssignModelsSheet(
                    proposal: proposal,
                    onUse: { viewModel.applyProposal(selected: $0) },
                    onNotNow: { viewModel.proposal = nil }
                )
            }
        }
    }

    private var sectionTabs: some View {
        HStack(spacing: 22) {
            ForEach(APIAndModelsSection.allCases, id: \.self) { item in
                Button { selectSection(item) } label: {
                    Text(item.rawValue)
                        .font(.system(size: 12.5, weight: section == item ? .medium : .regular))
                        .foregroundStyle(section == item ? MacSettingsTheme.text : MacSettingsTheme.text2)
                        .padding(.vertical, 14)
                        .overlay(alignment: .bottom) {
                            if section == item { Rectangle().fill(MacSettingsTheme.text).frame(height: 2) }
                        }
                }
                .buttonStyle(.plain)
                .focused($focusedSection, equals: item)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(focusedSection == item ? MacSettingsTheme.accent : .clear, lineWidth: 1.5) }
                .accessibilityValue(section == item ? "Selected" : "")
                .onMoveCommand { direction in
                    let items = APIAndModelsSection.allCases
                    guard direction == .left || direction == .right,
                          let index = items.firstIndex(of: item) else { return }
                    if direction == .right { selectSection(items[(index + 1) % items.count]) }
                    if direction == .left { selectSection(items[(index + items.count - 1) % items.count]) }
                    focusedSection = section
                }
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 18)
    }

    private func selectSection(_ next: APIAndModelsSection) {
        if next == .costs, section != .costs { usage.beginVisit() }
        section = next
    }

    private var presentedSheet: Binding<PresentedSheet?> {
        Binding(
            get: {
                if let proposal = viewModel.proposal { return .assign(proposal) }
                switch activeSheet {
                case .otherModel(let feature): return .otherModel(feature)
                case nil: return nil
                }
            },
            set: { newValue in
                guard newValue == nil else { return }
                activeSheet = nil
                viewModel.proposal = nil
            }
        )
    }

    // MARK: - On this Mac

    private var onDeviceBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "On this Mac")
            if viewModel.usesTinyASR {
                let ready = viewModel.hasTinyASR
                MacCard {
                    HStack(spacing: 14) {
                        Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(ready ? MacSettingsTheme.green : MacSettingsTheme.orange)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ready ? "TinyASR by Telegram" : "TinyASR is unavailable")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(MacSettingsTheme.text)
                            Text(ready
                                ? "Works offline in English, Russian and Ukrainian. Choose TinyASR in Models → Speech."
                                : "Restore the TinyASR model files on this Mac and reopen Whytap.")
                                .font(.system(size: 12))
                                .foregroundStyle(MacSettingsTheme.text2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .accessibilityElement(children: .combine)
                }
            } else {
                OnDeviceSpeechCard(viewModel: viewModel, model: onDeviceModel)
            }
        }
    }

    // MARK: - API keys

    private var keysBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "API keys")
            ProviderKeyTiles(viewModel: viewModel,
                onSaveResult: { keyNotice = KeyNotice(accepted: $0) },
                // The reason replaces the bare "Key not accepted".
                onSaveFailure: { keyNotice = KeyNotice(accepted: false, failureText: $0) })
        }
    }

    // MARK: - Models

    private var modelsBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                MacGroupTitle(title: "Models")
                if let banner = viewModel.unsetBanner {
                    unsetNote(banner)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(viewModel.aliasGroups.enumerated()), id: \.offset) { _, group in
                    aliasBanner(group)
                }
            }
            .padding(.bottom, viewModel.aliasGroups.isEmpty ? 0 : 10)
            VStack(spacing: 10) {
                ForEach(viewModel.sharedRows) { row in
                    MacCard(needsSetup: row.needsSetup) {
                        sharedRow(row)
                    }
                    .id("shared.\(row.kind.rawValue)")
                }
                ForEach(viewModel.groups.filter { $0.audioTranslate != nil }) { group in
                    MacCard(needsSetup: group.needsSetup) {
                        groupRow(group)
                    }
                    .id(group.id)
                }
            }
            advancedToggle
            if showAdvanced {
                VStack(spacing: 10) {
                    ForEach(viewModel.advancedGroups) { group in
                        MacCard(needsSetup: group.needsSetup) {
                            groupRow(group)
                        }
                        .id(group.id)
                    }
                }
            }
        }
        .confirmationDialog(
            pendingShared.map { Self.replaceQuestion($0) } ?? "",
            isPresented: Binding(get: { pendingShared != nil }, set: { if !$0 { pendingShared = nil } }),
            titleVisibility: .visible,
            presenting: pendingShared
        ) { pending in
            Button("Keep custom models") { applyShared(pending, replaceCustom: false) }
            Button("Replace them too") { applyShared(pending, replaceCustom: true) }
            Button("Cancel", role: .cancel) { pendingShared = nil }
        } message: { pending in
            Text(pending.custom.map(\.title).joined(separator: ", "))
        }
    }

    static func replaceQuestion(_ count: Int) -> String {
        count == 1 ? "1 feature has its own model. Replace it too?"
            : "\(count) features have their own model. Replace them too?"
    }

    private static func replaceQuestion(_ pending: PendingShared) -> String {
        replaceQuestion(pending.custom.count)
    }

    // MARK: - Shared Speech / LLM

    /// One model for every feature of its kind. Custom per-feature choices
    /// live under Advanced; the row counts them and asks before replacing.
    // WHY: .project-docs/decisions/2026-11-22-shared-model-rows.md
    private func sharedRow(_ row: SharedModelRow) -> some View {
        let automaticRouter = row.kind == .llm && row.choice?.account == .openRouter
            ? viewModel.llmRows.first(where: { viewModel.currentRoute(for: $0.feature) == row.choice })?.feature
            : nil
        return VStack(alignment: .leading, spacing: 0) {
            GeometryReader { geometry in
                let menuWidth = max(120, geometry.size.width - 28 - 116 - 12)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.kind.title)
                            .font(.system(size: 13))
                            .foregroundStyle(MacSettingsTheme.text)
                        Text(Self.sharedCaption(row.kind))
                            .font(.system(size: 10.5))
                            .foregroundStyle(MacSettingsTheme.text3)
                            .lineLimit(1)
                    }
                    .frame(width: 116, alignment: .leading)
                    SharedModelMenu(viewModel: viewModel, kind: row.kind, label: row.label,
                                    onAddKey: showKeySetup,
                                    onPick: { account, model in pickShared(row, account: account, model: model) },
                                    width: menuWidth)
                }
                .padding(.horizontal, 14)
                .frame(height: geometry.size.height)
            }
            .frame(height: 54)
            if row.kind == .llm, let route = row.choice {
                LLMControls(settings: viewModel.llmSettings, catalogs: viewModel.llmCatalogs, route: route,
                            allowsPriority: route.account != .openRouter || automaticRouter != nil)
                    .disabled(row.isChecking)
            }
            sharedStatus(row)
        }
        // The options themselves may be empty until discovery completes.
        .task(id: automaticRouter == nil ? nil : row.choice?.model) {
            if let automaticRouter { await viewModel.loadProviders(for: automaticRouter) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.kind.title)
        .accessibilityValue(row.needsSetup ? "\(row.label), Needs setup" : row.label)
    }

    static func sharedCaption(_ kind: SharedModelKind) -> String {
        switch kind {
        case .speech: return "Drop, voice, Meetings"
        case .llm: return "Text features"
        }
    }

    @ViewBuilder
    private func sharedStatus(_ row: SharedModelRow) -> some View {
        let lines = Self.sharedStatusLines(row)
        if row.isChecking || !lines.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                if row.isChecking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Checking…")
                    }
                    .foregroundStyle(MacSettingsTheme.text2)
                }
                ForEach(lines, id: \.self) { line in
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(MacSettingsTheme.orange)
            .padding(.horizontal, 14)
            .padding(.bottom, 9)
        }
    }

    /// Why the shared model does not reach every feature: what the last pick
    /// left out, then features it cannot serve and that still have no model.
    static func sharedStatusLines(_ row: SharedModelRow) -> [String] {
        var lines = row.notes
        for item in row.uncovered {
            let line = "\(item.feature.title): \(item.skipReason ?? "not available") · choose in Advanced"
            if !lines.contains(where: { $0.hasPrefix("\(item.feature.title):") }) { lines.append(line) }
        }
        return lines
    }

    private func pickShared(_ row: SharedModelRow, account: ProviderAccount, model: String) {
        let custom = viewModel.customModels(in: row, replacingWith: FeatureRoute(account: account, model: model))
        let pending = PendingShared(kind: row.kind, account: account, model: model, custom: custom)
        if custom.isEmpty {
            applyShared(pending, replaceCustom: false)
        } else {
            pendingShared = pending
        }
    }

    private func applyShared(_ pending: PendingShared, replaceCustom: Bool) {
        pendingShared = nil
        Task { await viewModel.selectShared(model: pending.model, account: pending.account,
                                            kind: pending.kind, replaceCustom: replaceCustom) }
    }

    private var advancedToggle: some View {
        Button {
            showAdvanced.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 12)
                    .accessibilityHidden(true)
                Text("Advanced")
                    .font(.system(size: 12, weight: .medium))
                Text("· models and settings per feature")
                    .font(.system(size: 12))
                    .foregroundStyle(MacSettingsTheme.text3)
                Spacer(minLength: 0)
            }
            .foregroundStyle(MacSettingsTheme.text2)
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(APIModelFeedbackStyle(focused: focusedAdvanced))
        .focused($focusedAdvanced)
        .padding(.top, 8)
        .accessibilityLabel("Advanced, models and settings per feature")
        .accessibilityValue(showAdvanced ? "Expanded" : "Collapsed")
    }

    /// A quiet count beside the title; Show lights up the rows it counts.
    private func unsetNote(_ text: String) -> some View {
        HStack(spacing: 4) {
            Text("\(text) ·").foregroundStyle(MacSettingsTheme.text3)
            Button("Show") { showUnsetTick += 1 }
                .buttonStyle(.plain)
                .foregroundStyle(MacSettingsTheme.accent)
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 6)
        .padding(.bottom, 7)
        .fixedSize()
    }

    private func aliasBanner(_ group: AliasGroupAction) -> some View {
        let count = group.features.count
        return bannerButton(
            text: "Switch \(count) \(count == 1 ? "feature" : "features") to \(group.to)",
            systemImage: "arrow.triangle.2.circlepath"
        ) {
            Task { await viewModel.apply(group) }
        }
    }

    private func bannerButton(text: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MacBanner(tone: .warn, systemImage: systemImage, text: text)
        }
        .buttonStyle(.plain)
    }

    /// A stable, compact summary opens its settings in place. Transport modes
    /// stay in routing policy rather than appearing beside every model.
    // WHY: docs/DESIGN.md — Model disclosure, 2026-10-20.
    private func groupRow(_ group: FeatureGroup) -> some View {
        let paired = group.rows.count > 1
        let expanded = expandedGroup == group.id
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                expandedGroup = expanded ? nil : group.id
            } label: {
                HStack(spacing: 12) {
                    Text(group.title)
                        .font(.system(size: 13))
                        .foregroundStyle(MacSettingsTheme.text)
                        .frame(width: 116, alignment: .leading)
                    HStack(spacing: 7) {
                        ForEach(Array(group.summaryParts.enumerated()), id: \.offset) { index, part in
                            if index > 0 {
                                Text("·").accessibilityHidden(true)
                            }
                            Text(part)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.text2)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .frame(height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(APIModelFeedbackStyle(focused: focusedGroup == group.id))
            .focused($focusedGroup, equals: group.id)
            .accessibilityLabel(group.title)
            .accessibilityValue(disclosureValue(group, expanded: expanded))
            .accessibilityHint(expanded ? "Hide model settings" : "Show model settings")
            .help(Self.helpText(group))
            .onKeyPress(.return) {
                expandedGroup = expanded ? nil : group.id
                return .handled
            }

            if expanded {
                MacRowSeparator()
                if group.covers(.agent) {
                    AgentModelControls(model: viewModel.agentModel, models: viewModel,
                                       onAddKey: showKeySetup, inAdvanced: true)
                } else {
                    expandedSettings(group, paired: paired)
                }
            }

            ForEach(group.rows.filter { $0.feature != .agent }) { row in
                statusLines(for: row, prefix: paired ? row.fieldLabel : nil)
            }
            if let issue = group.audioTranslate?.issue {
                subtitlesIssueLine(issue)
            }
        }
        .onKeyPress(.escape) {
            guard expanded else { return .ignored }
            expandedGroup = nil
            focusedGroup = group.id
            return .handled
        }
        .background(highlighted.contains(where: group.covers)
                    ? MacSettingsTheme.accent.opacity(0.16) : Color.clear)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: highlighted)
    }

    private static func helpText(_ group: FeatureGroup) -> String {
        if let slot = group.audioTranslate { return slot.label }
        return group.rows.map(\.selectionLabel).joined(separator: "\n")
    }

    private func expandedSettings(_ group: FeatureGroup, paired: Bool) -> some View {
        let hasLLM = group.rows.contains { SharedModelKind.llm.features.contains($0.feature) }
        return VStack(alignment: .leading, spacing: 8) {
            if let slot = group.audioTranslate {
                fixedModelRow(slot)
            }
            ForEach(group.rows) { row in
                let isLLM = SharedModelKind.llm.features.contains(row.feature)
                let shared = viewModel.sharedRow(.llm)
                let route = viewModel.currentRoute(for: row.feature)
                let busy = row.isChecking || (isLLM && shared?.isChecking == true)
                pickers(for: row, paired: paired, hasLLM: hasLLM)
                    .disabled(busy)
                if isLLM {
                    if let route {
                        LLMControls(settings: viewModel.llmSettings, catalogs: viewModel.llmCatalogs, route: route,
                                    feature: row.feature, usesSharedModel: route.account == shared?.choice?.account
                                        && route.model == shared?.choice?.model)
                            .disabled(busy)
                    }
                    if let choice = shared?.choice, choice != route {
                        APIModelAction(title: "Use shared model and settings", style: .ghost, isEnabled: !busy) {
                            Task { await viewModel.useSharedLLM(for: row.feature) }
                        }
                        .help("Use \(choice.model) and its shared settings for \(row.feature.title).")
                    }
                }
            }
            if group.title == "Drop Smart" {
                Text("The text model keeps ready messages unchanged and edits only when corrections or structure are useful.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func disclosureValue(_ group: FeatureGroup, expanded: Bool) -> String {
        let setup = group.needsSetup ? ", Needs setup" : ""
        return "\(expanded ? "Expanded" : "Collapsed"), \(group.summary)\(setup)"
    }

    private static let providerSlotWidth: CGFloat = 132

    /// Subtitles' model row, laid out like every single-model row: the same
    /// model control and picker, offering Soniox and OpenAI. Only an engine
    /// whose key can be read can be picked; the other names the key it needs.
    /// Without a working key for the chosen engine the card shows the same
    /// setup contour as any row without a model.
    // WHY: .project-docs/decisions/2026-11-28-subtitle-engine-choice.md
    private func fixedModelRow(_ slot: AudioTranslateSlot) -> some View {
        GeometryReader { geometry in
            let modelWidth = max(90, geometry.size.width - 52 - 20 - Self.providerSlotWidth)
            HStack(spacing: 10) {
                Text("Engine")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MacSettingsTheme.text2)
                    .frame(width: 52, alignment: .leading)
                SubtitlesModelMenu(viewModel: viewModel, onAddKey: showKeySetup, width: modelWidth)
                Color.clear.frame(width: Self.providerSlotWidth, height: 1)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: MacPopupMetrics.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Subtitles")
        .accessibilityValue(slot.isActive ? "" : "Needs setup")
        .help(slot.isActive ? slot.label : "Add a Soniox or OpenAI key in API keys, then choose the model here.")
    }

    /// The chosen Subtitles engine's key problem, styled like a row's status.
    private func subtitlesIssueLine(_ issue: String) -> some View {
        HStack(spacing: 6) {
            Text("\(issue) ·")
            Button("Open API keys", action: showKeySetup)
                .buttonStyle(.plain)
                .foregroundStyle(MacSettingsTheme.accent)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(MacSettingsTheme.orange)
        .padding(.horizontal, 14)
        .padding(.top, -3)
        .padding(.bottom, 9)
    }

    private func pickers(for row: FeatureRow, paired: Bool, hasLLM: Bool) -> some View {
        GeometryReader { geometry in
            let labelWidth: CGFloat = hasLLM ? 116 : 52
            let spacing: CGFloat = hasLLM ? 12 : 10
            let reserveProvider = !hasLLM || row.provider != nil
            let providerWidth = Self.providerSlotWidth
            let modelWidth = max(90, geometry.size.width - labelWidth - spacing - (reserveProvider ? providerWidth + spacing : 0))
            HStack(spacing: spacing) {
                Text(paired ? row.fieldLabel : "Model")
                    .font(.system(size: hasLLM ? 12 : 11.5))
                    .foregroundStyle(hasLLM ? MacSettingsTheme.text : MacSettingsTheme.text2)
                    .frame(width: labelWidth, alignment: .leading)
                ModelMenu(
                    viewModel: viewModel,
                    feature: row.feature,
                    label: row.selectionLabel,
                    onAddKey: showKeySetup,
                    width: modelWidth
                )
                Group {
                    if let choice = row.provider {
                        ProviderMenu(viewModel: viewModel, feature: row.feature, choice: choice,
                                     width: providerWidth)
                    } else if reserveProvider {
                        Color.clear.frame(width: providerWidth, height: 1)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(height: MacPopupMetrics.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.feature.title)
        .accessibilityValue(row.status == .notSet ? "Needs setup" : "")
        .help(row.status == .notSet ? "Choose a model and add its provider key in API keys." : row.selectionLabel)
    }

    /// `prefix` names the part when a function has more than one route.
    @ViewBuilder
    private func statusLines(for row: FeatureRow, prefix: String? = nil) -> some View {
        let status = statusLine(for: row)
        if status != nil || row.message != nil {
            VStack(alignment: .leading, spacing: 3) {
                if let status {
                    HStack(spacing: 6) {
                        if row.isChecking { ProgressView().controlSize(.mini) }
                        Text(prefix.map { "\($0): \(status.text)" } ?? status.text)
                        if let action = status.action {
                            Button(action.title, action: action.run)
                                .buttonStyle(.plain)
                                .foregroundStyle(MacSettingsTheme.accent)
                        }
                    }
                }
                if let message = row.message {
                    HStack(spacing: 6) {
                        Text(prefix.map { "\($0): \(message)" } ?? message).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(row.isChecking ? MacSettingsTheme.text2 : MacSettingsTheme.orange)
            .padding(.horizontal, 14)
            .padding(.top, -3)
            .padding(.bottom, 9)
        }
    }

    private struct StatusLine {
        struct Action {
            let title: String
            let run: () -> Void
        }
        let text: String
        var action: Action?
    }

    /// The row's problem as text with its one action; `nil` when it is fine.
    private func statusLine(for row: FeatureRow) -> StatusLine? {
        if row.isChecking { return StatusLine(text: "Checking…") }
        switch row.status {
        case .ok:
            return nil
        case .notSet:
            return nil
        case .keyProblem:
            return StatusLine(text: "Key problem")
        case .billingProblem(let message):
            return StatusLine(text: message)
        case .notVerified:
            return StatusLine(text: "Not verified ·", action: .init(title: "Check now") {
                Task { await viewModel.checkNow(row.feature) }
            })
        case .removedByProvider:
            return StatusLine(text: "Removed by provider ·", action: .init(title: "Choose model") {
                chooseModel(for: row.feature)
            })
        case .deprecatedAlias(let target):
            let group = viewModel.aliasGroups.first { $0.features.contains(row.feature) }
            return StatusLine(
                text: "Alias of \(target)",
                action: group.map { group in
                    .init(title: "Switch to \(target)") { Task { await viewModel.apply(group) } }
                }
            )
        case .expiring(let date):
            return StatusLine(text: "Expires \(date.formatted(date: .abbreviated, time: .omitted))")
        case .notSupported(let reason):
            return StatusLine(text: "Not supported yet: \(reason) ·", action: .init(title: "Check now") {
                Task { await viewModel.checkNow(row.feature) }
            })
        }
    }

    /// The menu cannot be opened from code: the window below takes a model ID
    /// from a provider with a key; with none, it asks for a key first.
    private func chooseModel(for feature: AIFeature) {
        if viewModel.sections(for: feature).isEmpty { showKeySetup() }
        else { activeSheet = .otherModel(feature) }
    }

    private func showKeySetup() {
        activeSheet = nil
        section = .keys
    }

    // MARK: - Focus

    /// Scrolls to the row, lights it for a second and gives the binding back.
    private func focus(_ feature: AIFeature, scroller: ScrollViewProxy) {
        section = .models
        Task { @MainActor in
            await Task.yield()
            focusedFeature = nil
            highlight([feature], scrollTo: feature, scroller: scroller, seconds: 1)
        }
    }

    /// Scrolls to `target` and tints the rows of `features` for a moment.
    private func highlight(_ features: Set<AIFeature>, scrollTo target: AIFeature,
                           scroller: ScrollViewProxy, seconds: Double = 2.5) {
        let groups = target == .agent ? viewModel.advancedGroups : viewModel.groups
        guard let group = groups.first(where: { $0.covers(target) }) else { return }
        if group.audioTranslate == nil { showAdvanced = true }
        expandedGroup = group.id
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            scroller.scrollTo(group.id, anchor: .center)
        }
        highlighted = features
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if highlighted == features { highlighted = [] }
        }
    }
}

/// The one place a provider kind becomes a brand mark. A kind without a brand
/// asset (a user's server, this Mac) shows an SF Symbol.
@MainActor
struct ProviderKindIcon: View {
    private let assetName: String?
    private let systemName: String
    var size: CGFloat

    init(kind: AIProviderKind, size: CGFloat = 16) {
        assetName = Self.assetName(for: kind)
        systemName = Self.systemName(for: kind)
        self.size = size
    }

    /// A key tile outside the model providers (Tavily web search) draws its bundled mark the same way.
    init(assetName: String, size: CGFloat = 16) {
        self.assetName = assetName
        systemName = "globe"
        self.size = size
    }

    var body: some View {
        if let assetName {
            ProviderBrandIcon(assetName: assetName, size: size)
        } else {
            ProviderBrandIcon(systemName: systemName, size: size)
        }
    }

    static func systemName(for kind: AIProviderKind) -> String {
        switch kind {
        case .onDevice: return TranscriptionProviderBrand.whytapRingSymbol
        case .soniox, .deepgram, .elevenLabs, .openRouter, .openAI, .anthropic, .openAICompatible: return "server.rack"
        }
    }

    static func assetName(for kind: AIProviderKind) -> String? {
        switch kind {
        case .soniox: return "soniox"
        case .deepgram: return "deepgram"
        case .elevenLabs: return "elevenlabs"
        case .openRouter: return "openrouter"
        case .openAI: return TranscriptionProviderBrand.openAI.assetName
        case .anthropic: return TranscriptionProviderBrand.anthropic.assetName
        case .openAICompatible, .onDevice: return nil
        }
    }
}

private extension View {
    func chipBackground() -> some View {
        self
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(MacSettingsTheme.controlBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// Chips left to right, wrapping to the next line when the width runs out.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(in: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(in: bounds.width, subviews: subviews)
        for (subview, origin) in zip(subviews, arranged.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(in width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            usedWidth = max(usedWidth, x - spacing)
        }
        return (origins, CGSize(width: usedWidth, height: y + lineHeight))
    }
}
