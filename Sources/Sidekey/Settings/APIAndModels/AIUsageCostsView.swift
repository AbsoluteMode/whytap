import Combine
import SwiftUI

enum AIUsagePeriod: String, CaseIterable, Identifiable {
    case today, yesterday, week, month, lastMonth, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .week: return "Last 7 days"
        case .month: return "This month"
        case .lastMonth: return "Last month"
        case .custom: return "Custom dates…"
        }
    }
    func interval(now: Date, start: Date, end: Date, calendar: Calendar = .current) -> DateInterval? {
        guard let today = calendar.dateInterval(of: .day, for: now) else { return nil }
        let first: Date
        switch self {
        case .today: return today
        case .yesterday: return calendar.dateInterval(of: .day, for: today.start.addingTimeInterval(-1))
        case .week:
            guard let day = calendar.date(byAdding: .day, value: -6, to: now) else { return nil }
            first = calendar.startOfDay(for: day)
        case .month, .lastMonth:
            guard let month = calendar.dateInterval(of: .month, for: now) else { return nil }
            if self == .lastMonth {
                return calendar.dateInterval(of: .month, for: month.start.addingTimeInterval(-1))
            }
            first = month.start
        case .custom:
            first = calendar.startOfDay(for: start)
            guard let last = calendar.dateInterval(of: .day, for: end),
                  first <= last.start, last.end <= today.end else { return nil }
            return DateInterval(start: first, end: last.end)
        }
        return DateInterval(start: first, end: today.end)
    }
}

private extension AIUsageEvent {
    /// Older builds estimated zero for speech without a measured duration.
    /// Leave the journal intact and continue to honor explicit provider zeros.
    var usableAmount: Double? {
        if basis == .estimated, amount == 0, audioSeconds == 0,
           context.account == .soniox || context.account == .openAI,
           context.feature.mode == .realtime || context.feature.mode == .recorded {
            return nil
        }
        return amount
    }
}

struct AIUsageTotal {
    let currency: AIUsageCurrency
    private(set) var callCount = 0
    private(set) var amount = 0.0
    private(set) var estimated = false
    private(set) var unpricedCount = 0

    init(events: [AIUsageEvent], currency: AIUsageCurrency) {
        self.currency = currency
        for event in events where event.currency == currency {
            callCount += 1
            guard let value = event.usableAmount else { unpricedCount += 1; continue }
            amount += value
            if event.basis == .estimated { estimated = true }
        }
    }

    var incomplete: Bool { unpricedCount > 0 }
    var detail: String? {
        let unpriced = incomplete ? "\(unpricedCount) unpriced \(unpricedCount == 1 ? "call" : "calls")" : nil
        let parts = [estimated ? "Estimated" : nil, unpriced].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    var text: String {
        guard callCount > 0 else { return "—" }
        guard callCount > unpricedCount else { return "Unavailable" }
        let number: String
        if currency == .usd {
            if amount > 0 && amount < 0.0001 { number = "< $0.0001" }
            else { number = String(format: amount > 0 && amount < 0.01 ? "$%.4f" : "$%.2f", amount) }
        } else {
            number = amount > 0 && amount < 0.1 ? "< 0.1" : amount.formatted(.number.precision(.fractionLength(0...1)))
        }
        return number
    }
}

/// One Price column, with each unit retained even when a feature has used
/// both providers. Different currencies are never added to one number.
struct AIUsagePrice {
    let lines: [Line]
    struct Line: Identifiable {
        let currency: AIUsageCurrency
        let value: String
        let detail: String?
        var id: AIUsageCurrency { currency }
    }
    init(events: [AIUsageEvent]) {
        lines = [AIUsageCurrency.usd, .elevenLabsCredits].compactMap { currency -> Line? in
            let total = AIUsageTotal(events: events, currency: currency)
            guard total.callCount > 0 else { return nil }
            let value = total.callCount == total.unpricedCount
                ? (currency == .usd ? "USD unavailable" : "Credits unavailable")
                : total.text + (currency == .elevenLabsCredits ? " credits" : "")
            return Line(currency: currency, value: value, detail: total.detail)
        }
    }
    var text: String {
        lines.map { [$0.value, $0.detail].compactMap { $0 }.joined(separator: ". ") }.joined(separator: "\n")
    }
}

struct AIUsageCostRow: Identifiable, Equatable {
    let title: String
    let events: [AIUsageEvent]
    let models: [AIUsageModelRow]
    var id: String { title }

    init(title: String, events: [AIUsageEvent]) {
        self.title = title
        self.events = events
        models = Dictionary(grouping: events, by: {
            [$0.context.storedAccountID, $0.llmTier?.rawValue ?? "", $0.context.model].joined(separator: "|")
        })
            .map { AIUsageModelRow(id: $0.key, events: $0.value) }
            .sorted {
                let order = $0.model.localizedStandardCompare($1.model)
                if order != .orderedSame { return order == .orderedAscending }
                if $0.provider != $1.provider { return $0.provider < $1.provider }
                return $0.id < $1.id
            }
    }

    var summary: String {
        // Service tiers split prices in the popover, not the model count.
        let count = Set(models.map { $0.events[0].context.storedAccountID + "|" + $0.model }).count
        let modelCount = count == 1 ? "1 model" : "\(count.formatted()) models"
        return "\(Self.calls(events.count)) · \(modelCount)"
    }

    static func calls(_ count: Int) -> String {
        count == 1 ? "1 call" : "\(count.formatted()) calls"
    }

    /// Keep historical calls under their parent even after a route leaves Models.
    // WHY: .project-docs/decisions/2026-11-27-agent-harness-cli.md
    static let layout: [(title: String, features: [AIFeature])] = FeatureGroup.layout.map { group in
        switch group.features.first {
        case .dropSmart: return (group.title, group.features + [.dropSmartDecision])
        case .meetings: return (group.title, group.features + [.retiredMeetingText, .retiredMeetingAudio])
        case .agentVoice: return ("Agent", [.agent] + group.features)
        default: return group
        }
    }

    static func grouped(_ events: [AIUsageEvent]) -> [Self] {
        layout.compactMap { group in
            let used = events.filter { group.features.contains($0.context.feature) }
            return used.isEmpty ? nil : Self(title: group.title, events: used)
        }
    }
}

struct AIUsageModelRow: Identifiable, Equatable {
    let id: String
    let events: [AIUsageEvent]
    var model: String { events[0].context.model }
    var provider: String {
        let name = events[0].context.providerName
        return events[0].llmTier.map { "\(name) · \($0.title)" } ?? name
    }
    var currency: AIUsageCurrency { events[0].currency }
    var total: String { AIUsagePrice(events: events).text }
    var recordedMinutes: Double { events.reduce(0) { $0 + $1.audioSeconds } / 60 }
    var pricingExplanation: String? {
        guard currency == .elevenLabsCredits, events.contains(where: { $0.amount == nil }) else { return nil }
        // A failed batch attempt has no measured duration in the journal.
        // Do not imply a broken credit lookup or borrow the realtime model's rate.
        if events.contains(where: { $0.amount == nil && $0.audioSeconds <= 0 }) {
            return "Some audio durations were not recorded; those credits cannot be estimated."
        }
        return "Credit rate unavailable for this model."
    }
}

/// The journal includes providers that can no longer be selected in Models.
enum AIUsageProvider: Hashable {
    case current(AIProviderKind)
    case historical(String)

    init(_ context: AIUsageContext) {
        if let account = context.account { self = .current(account.kind) }
        else { self = .historical(context.providerName) }
    }

    var displayName: String {
        switch self {
        case .current(let kind): return kind.displayName
        case .historical(let name): return name
        }
    }
}

@MainActor
final class AIUsageCostsViewModel: ObservableObject {
    @Published var period: AIUsagePeriod = .month
    @Published var start = Calendar.current.dateInterval(of: .month, for: Date())!.start
    @Published var end = Date()
    @Published private(set) var events: [AIUsageEvent] = [] {
        didSet { updateBreakdown() }
    }
    @Published var provider: AIUsageProvider? {
        didSet { updateBreakdown() }
    }
    private(set) var providers: [AIUsageProvider] = []
    private(set) var pricedEvents: [AIUsageEvent] = []
    private(set) var rows: [AIUsageCostRow] = []
    @Published private(set) var loading = true
    @Published private(set) var failed = false
    @Published private(set) var loadedInterval: DateInterval?
    @Published private(set) var pricingLoading = false
    @Published private var sonioxUnavailable = false
    @Published private var elevenLabsRateUnavailable = false
    @Published private var saveFailed = false
    var pricingMessage: String? {
        var messages: [String] = []
        if saveFailed { messages.append("Couldn’t save updated prices. Showing saved costs. Try Refresh.") }
        if sonioxUnavailable && (provider == nil || provider == .current(.soniox)) {
            messages.append("Soniox API prices unavailable. Showing estimates where available.")
        }
        if elevenLabsRateUnavailable && (provider == nil || provider == .current(.elevenLabs)) {
            messages.append("ElevenLabs credit rate unavailable for some models.")
        }
        return messages.isEmpty ? nil : messages.joined(separator: " ")
    }
    let store: AIUsageStore
    private let loadPrices: ([AIUsageEvent]) async -> AIUsageRecorder.Prices
    private var generation = UUID()
    init(store: AIUsageStore,
         loadPrices: @escaping ([AIUsageEvent]) async -> AIUsageRecorder.Prices = AIUsageRecorder.speechPrices) {
        self.store = store; self.loadPrices = loadPrices
    }

    /// The filter only changes the presentation of the journal already on screen.
    private func updateBreakdown() {
        var available = Set(events.map { AIUsageProvider($0.context) })
        if let provider {
            available.insert(provider)
            pricedEvents = events.filter { AIUsageProvider($0.context) == provider }
        } else {
            pricedEvents = events
        }
        providers = available.sorted { $0.displayName < $1.displayName }
        rows = AIUsageCostRow.grouped(pricedEvents)
    }

    func beginVisit(now: Date = Date()) {
        period = .month
        provider = nil
        start = Calendar.current.dateInterval(of: .month, for: now)?.start ?? now
        end = now
    }

    func load(_ interval: DateInterval?) async {
        guard !Task.isCancelled else { return }
        let token = UUID(); generation = token
        sonioxUnavailable = false; elevenLabsRateUnavailable = false; saveFailed = false
        failed = false
        guard let interval else {
            loadedInterval = nil; events = []; loading = false; pricingLoading = false
            return
        }
        // Keep this period's table in place during a manual or automatic refresh.
        loading = loadedInterval != interval
        pricingLoading = !loading
        defer {
            if generation == token { loading = false; pricingLoading = false }
        }
        let result: [AIUsageEvent]
        do {
            result = try await store.events(from: interval.start, to: interval.end)
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            loadedInterval = nil; events = []; failed = true
            return
        }
        guard generation == token, !Task.isCancelled else { return }
        events = result; loadedInterval = interval; loading = false
        guard !result.isEmpty else { return }
        pricingLoading = true
        let prices = await loadPrices(result)
        guard generation == token, !Task.isCancelled else { return }
        sonioxUnavailable = prices.sonioxUnavailable
        elevenLabsRateUnavailable = prices.elevenLabsRateUnavailable
        guard result != prices.events else { return }
        do {
            // The price lookup enriches the original calls in place. Leave the
            // journal's other rows alone and use its authoritative merged prices.
            for (original, updated) in zip(result, prices.events) where original != updated && updated.amount != nil {
                guard generation == token, !Task.isCancelled else { return }
                try await store.insert(updated)
            }
            let saved = try await store.events(from: interval.start, to: interval.end)
            guard generation == token, !Task.isCancelled else { return }
            events = saved
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            saveFailed = true
        }
    }
}

/// One surface with a nearby period control, feature totals and contextual
/// model detail. No current-route lookup: every row comes from recorded usage.
@MainActor
struct AIUsageCostsView: View {
    private struct LoadRequest: Equatable {
        let interval: DateInterval?
        let revision: Int
    }

    @ObservedObject var model: AIUsageCostsViewModel
    @State private var revision = 0
    /// One open "Models used" detail for the whole table.
    @StateObject private var modelsHover: AIUsageModelsHoverController
    @Environment(\.isEnabled) private var isEnabled
    let now: () -> Date
    init(model: AIUsageCostsViewModel, now: @escaping () -> Date = Date.init,
         modelsHover: AIUsageModelsHoverController? = nil) {
        self.model = model; self.now = now
        _modelsHover = StateObject(wrappedValue: modelsHover ?? AIUsageModelsHoverController())
    }
    private var interval: DateInterval? { model.period.interval(now: now(), start: model.start, end: model.end) }

    var body: some View {
        let request = LoadRequest(interval: interval, revision: revision)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .top, spacing: 10) {
                        Text("Costs").font(.system(size: 15, weight: .semibold))
                            .fixedSize().frame(height: MacPopupMetrics.height)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { filters }
                            VStack(alignment: .leading, spacing: 7) { filters }
                        }
                        Spacer(minLength: 0)
                        HStack(spacing: 9) {
                            if model.pricingLoading { ProgressView().controlSize(.small).accessibilityLabel("Checking prices") }
                            AIUsageRefreshButton(isEnabled: interval != nil && !model.loading && !model.pricingLoading) {
                                revision += 1
                            }
                        }.fixedSize().frame(height: MacPopupMetrics.height)
                    }
                    if let interval {
                        Text(dateLabel(interval)).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                    }
                    if model.period == .custom {
                        HStack(spacing: 16) {
                            AIUsageDateControl(title: "From", date: $model.start, latest: now())
                            AIUsageDateControl(title: "To", date: $model.end, latest: now())
                        }.font(.system(size: 12))
                    }
                    if interval == nil {
                        Text("Choose an end date on or after the start date.").foregroundStyle(MacSettingsTheme.red)
                    }
                    if let interval, model.loadedInterval == interval, let message = model.pricingMessage {
                        Text(message).font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                    }
                }.padding(18)

                if model.failed && interval != nil {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Couldn’t load cost history.")
                        AIUsageRefreshButton(title: "Retry", isEnabled: !model.loading && !model.pricingLoading) {
                            revision += 1
                        }
                    }.padding(18)
                } else if interval != nil && (model.loading || model.loadedInterval != interval) {
                    ProgressView("Loading usage…").padding(24)
                } else if interval != nil {
                    if model.pricedEvents.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            if let provider = model.provider, !model.events.isEmpty {
                                Text("No \(provider.displayName) calls in this period")
                                Button("Show all providers") { model.provider = nil }
                                    .buttonStyle(.link)
                            } else {
                                Text("No activity in this period")
                                Text("Choose another period to see earlier calls.")
                                    .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                            }
                        }.font(.system(size: 13, weight: .medium)).padding(18)
                    } else {
                        table
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Rows report frames in this space; the anchor, outside the scroll
        // content, maps it to the screen (see AIUsageModelsHoverController).
        .coordinateSpace(.named(AIUsageModelsHoverController.coordinateSpace))
        .background(AIUsageHoverAnchorView { modelsHover.setAnchor($0) })
        .onContinuousHover(coordinateSpace: .local) { _ in modelsHover.checkPointer() }
        .foregroundStyle(MacSettingsTheme.text)
        .task(id: request) { await model.load(request.interval) }
        .onAppear { modelsHover.start() }
        .onChange(of: isEnabled, initial: true) { _, enabled in modelsHover.setEnabled(enabled) }
        .onDisappear { modelsHover.retain(rows: [AIUsageCostRow]()); modelsHover.stop() }
        // Observed outside the conditionally shown table, so loading, empty
        // and error states retire every row's hover state too.
        .onChange(of: visibleRows, initial: true) { _, rows in modelsHover.retain(rows: rows) }
        .onReceive(NotificationCenter.default.publisher(for: AIUsageStore.changed)) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: SettingsWindowController.didStartVisit)) { _ in
            model.beginVisit(now: now())
            revision += 1
        }
    }

    @ViewBuilder private var filters: some View {
        MacMenu(title: model.period.title, minWidth: 140, maxWidth: 180, showsFeedback: true) {
            ForEach(AIUsagePeriod.allCases) { period in
                Button { model.period = period } label: {
                    if model.period == period { Label(period.title, systemImage: "checkmark") }
                    else { Text(period.title) }
                }
            }
        }.accessibilityLabel("Cost period")
        if model.providers.count > 1 || model.provider != nil {
            MacMenu(title: model.provider?.displayName ?? "All providers", minWidth: 140, maxWidth: 200, showsFeedback: true) {
                Button { model.provider = nil } label: {
                    if model.provider == nil { Label("All providers", systemImage: "checkmark") }
                    else { Text("All providers") }
                }
                Divider()
                ForEach(model.providers, id: \.self) { provider in
                    Button { model.provider = provider } label: {
                        if model.provider == provider { Label(provider.displayName, systemImage: "checkmark") }
                        else { Text(provider.displayName) }
                    }
                }
            }.accessibilityLabel("Cost provider")
        }
    }

    /// The feature rows on screen now; empty whenever the table is not shown.
    private var visibleRows: [AIUsageCostRow] {
        guard !model.failed, let interval, !model.loading, model.loadedInterval == interval else { return [] }
        return model.rows
    }

    private var table: some View {
        let rows = model.rows
        return VStack(spacing: 0) {
            // The total leads: it is the answer the period was chosen for, and
            // it no longer sits under a list that can be longer than the pane.
            divider
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Total")
                    Text(AIUsageCostRow.calls(model.pricedEvents.count))
                        .font(.system(size: 11.5, weight: .regular)).foregroundStyle(MacSettingsTheme.text2)
                }.frame(maxWidth: .infinity, alignment: .leading)
                AIUsagePriceLabel(events: model.pricedEvents)
            }.font(.system(size: 13, weight: .semibold)).monospacedDigit().padding(18)
            divider
            HStack(spacing: 12) {
                Text("Feature").frame(maxWidth: .infinity, alignment: .leading)
                Text("Price").frame(width: 190, alignment: .trailing)
            }.font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2).padding(.horizontal, 18).padding(.vertical, 10)
            divider
            ForEach(rows) { row in
                AIUsageFeatureCostRow(row: row, hover: modelsHover)
                if row.id != rows.last?.id { divider }
            }
        }
    }
    private var divider: some View { Rectangle().fill(MacSettingsTheme.rowSeparator).frame(height: 0.5) }
    private func dateLabel(_ interval: DateInterval) -> String {
        let last = interval.end.addingTimeInterval(-1)
        let format = Date.FormatStyle(date: .abbreviated, time: .omitted)
        if Calendar.current.isDate(interval.start, inSameDayAs: last) { return interval.start.formatted(format) }
        return interval.start.formatted(format) + " – " + last.formatted(format)
    }
}

@MainActor
private struct AIUsageRefreshButton: View {
    var title = "Refresh"
    let isEnabled: Bool
    let action: () -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(title, action: action)
            .buttonStyle(AIUsageControlStyle(hovered: hovered, focused: focused, compactLabel: true))
            .focused($focused)
            .disabled(!isEnabled)
            .onHover { hovered = isEnabled && $0 }
            .onChange(of: isEnabled) { _, enabled in if !enabled { hovered = false } }
    }
}

struct AIUsageControlStyle: ButtonStyle {
    let hovered: Bool
    let focused: Bool
    var compactLabel = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, compactLabel ? 12 : 0).padding(.vertical, compactLabel ? 5 : 0)
            .foregroundStyle(MacSettingsTheme.text)
            .background(compactLabel ? MacSettingsTheme.controlBg : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .fill(MacSettingsTheme.text.opacity(isEnabled ? (configuration.isPressed ? 0.16 : (hovered ? 0.08 : 0)) : 0))
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isEnabled && focused ? MacSettingsTheme.accent : .clear, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.42)
    }
}

@MainActor
private struct AIUsageFeatureCostRow: View {
    let row: AIUsageCostRow
    @ObservedObject var hover: AIUsageModelsHoverController
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button { hover.send(.clicked(row.id)) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).font(.system(size: 13, weight: .medium))
                    Text(row.summary)
                        .font(.system(size: 11.5, weight: .regular)).foregroundStyle(MacSettingsTheme.text2)
                }
                .fixedSize(horizontal: false, vertical: true).contentShape(Rectangle())
            }
            .buttonStyle(AIUsageControlStyle(hovered: false, focused: focused)).focused($focused)
            .accessibilityLabel("\(row.title), \(row.summary)")
            .accessibilityHint("Shows model costs")
            .onChange(of: focused) { _, value in
                hover.send(value ? .focused(row.id) : .unfocused(row.id))
            }
            // The detail opens beside the name wherever on the row the
            // pointer is; the table's controller presents it from this frame.
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(AIUsageModelsHoverController.coordinateSpace))
            } action: { hover.setNameFrame($0, for: row.id) }
            Spacer(minLength: 0)
            AIUsagePriceLabel(events: row.events)
        }
        .font(.system(size: 13)).monospacedDigit().padding(.horizontal, 18).padding(.vertical, 10)
        .background(isEnabled && hover.state.highlighted(row.id) ? MacSettingsTheme.hover : .clear)
        // The whole row is the target: its frame, not a per-row hover flag,
        // decides whether the pointer is on it.
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(AIUsageModelsHoverController.coordinateSpace))
        } action: { hover.setRowFrame($0, for: row.id) }
        .contentShape(Rectangle())
        .onHover { _ in if isEnabled { hover.checkPointer() } }
        .onTapGesture { if isEnabled { hover.send(.clicked(row.id)) } }
        .onChange(of: isEnabled) { _, enabled in if !enabled { hover.send(.disabled) } }
        .onExitCommand { hover.send(.escape) }
    }
}

struct AIUsagePriceLabel: View {
    let events: [AIUsageEvent]
    var width: CGFloat = 190
    var body: some View {
        let price = AIUsagePrice(events: events)
        // WHY: docs/DESIGN.md — Costs use visible words for estimates and omitted calls.
        VStack(alignment: .trailing, spacing: 9) {
            ForEach(price.lines) { line in
                VStack(alignment: .trailing, spacing: 3) {
                    Text(line.value)
                    if let detail = line.detail {
                        Text(detail)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(MacSettingsTheme.text2)
                    }
                }
            }
        }
        .multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: width, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(price.text)
        .help("Estimated amounts are calculated from recorded usage. Unpriced calls are excluded. ElevenLabs credits are separate from USD.")
    }
}

/// A calendar popover avoids NSDatePicker's persistent selected text segment.
/// Its closed control shares the period menu's geometry, fill and typography.
@MainActor
struct AIUsageDateControl: View {
    let title: String
    @Binding var date: Date
    let latest: Date
    @State private var presented = false
    @State private var hovered = false
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Button { presented.toggle() } label: {
                MacPopupLabel(title: date.formatted(date: .numeric, time: .omitted), minWidth: 116, maxWidth: 136)
            }
            .buttonStyle(AIUsageControlStyle(hovered: hovered, focused: focused))
            .focused($focused)
            .onHover { hovered = $0 }
            .accessibilityLabel("\(title) date")
            .accessibilityValue(date.formatted(date: .complete, time: .omitted))
            .popover(isPresented: $presented, arrowEdge: .bottom) {
                AIUsageDateCalendar(title: title, date: $date, latest: latest) { presented = false }
            }
        }
        .onExitCommand { presented = false }
    }
}

@MainActor
struct AIUsageModelsPopover: View {
    let row: AIUsageCostRow
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The feature's total leads here as well, above its models.
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text("\(row.title) · Models used").font(.system(size: 12.5, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                AIUsagePriceLabel(events: row.events, width: 150)
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
            }.padding(.bottom, 10)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(row.models) { item in
                        HStack(spacing: 18) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.model).font(.system(size: 12, weight: .medium)).textSelection(.enabled)
                                Text("\(item.provider) · \(AIUsageCostRow.calls(item.events.count))")
                                    .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                                if item.recordedMinutes > 0 {
                                    Text(item.recordedMinutes.formatted(.number.precision(.fractionLength(0...2))) + " min recorded")
                                        .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                                }
                                if let explanation = item.pricingExplanation {
                                    Text(explanation)
                                        .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            AIUsagePriceLabel(events: item.events, width: 150)
                                .font(.system(size: 12)).monospacedDigit()
                        }.padding(.vertical, 10)
                        if item.id != row.models.last?.id { Divider() }
                    }
                }
            }.frame(height: min(320, row.models.reduce(CGFloat(0)) { $0 + ($1.pricingExplanation == nil ? 76 : 112) }))
            if row.events.contains(where: { $0.usableAmount == nil }) {
                Text("Calls without a usable price are excluded from the numeric total.")
                    .font(.system(size: 11.5)).foregroundStyle(MacSettingsTheme.text2).padding(.top, 9)
            }
        }.padding(16).frame(width: 390).foregroundStyle(MacSettingsTheme.text)
    }
}
