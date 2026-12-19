import Combine
import Foundation

/// The island gets only a one-shot appearance callback. It never needs a
/// key, a source name or a reference to the vault.
struct CaseHistoryNotice: Identifiable {
    let id: UUID
    let appeared: @MainActor () -> Void
}

@MainActor
final class CaseHistoryCheck: ObservableObject {
    struct Finding: Hashable {
        let source: CaseHistorySource
        let key: UUID
    }

    @Published private var enabledSince: [CaseHistorySource: Date]
    var sources: Set<CaseHistorySource> { Set(enabledSince.keys) }
    @Published private(set) var status: [CaseHistorySource: CaseHistoryReader.Status] = [:]
    @Published private(set) var findings: Set<Finding> = []
    @Published private(set) var notice: CaseHistoryNotice?

    private var sessions: Set<UUID> = []
    private var worker: Task<Void, Never>?
    private let home: URL?
    private let defaults: UserDefaults?
    private let interval: Duration
    private static let preference = "case.history.sources"
    private static func positionsKey(_ source: CaseHistorySource) -> String {
        "case.history.position." + source.rawValue
    }

    init(home: URL? = nil, defaults: UserDefaults? = nil, interval: Duration = .seconds(15)) {
        self.home = home
        self.defaults = defaults
        self.interval = interval
        let saved = defaults?.dictionary(forKey: Self.preference) as? [String: Date] ?? [:]
        enabledSince = Dictionary(uniqueKeysWithValues: CaseHistorySource.allCases.compactMap { source in
            saved[source.rawValue].map { (source, $0) }
        })
    }

    deinit { worker?.cancel() }

    // WHY: .project-docs/decisions/2026-12-19-case-history-check.md
    // The drawer and Toolbox have separate authentication timers. A broker
    // load never counts as an unlocked session, nor does closing a drawer
    // end one. Nothing here resets the idle timer or asks for authentication.
    func unlocked(_ session: UUID, payload: CaseVaultPayload?) {
        if sessions.insert(session).inserted, sessions.count == 1 { restart(payload) }
    }

    func locked(_ session: UUID) {
        guard sessions.remove(session) != nil, sessions.isEmpty else { return }
        restart(nil)
        notice = nil
    }

    func setEnabled(_ enabled: Bool, for source: CaseHistorySource, payload: CaseVaultPayload?) {
        guard !sessions.isEmpty, sources.contains(source) != enabled else { return }
        if enabled {
            enabledSince[source] = Date()
        } else {
            enabledSince[source] = nil
            findings = findings.filter { $0.source != source }
            status[source] = nil
            if findings.isEmpty { notice = nil }
        }
        let saved = Dictionary(uniqueKeysWithValues: enabledSince.map { ($0.key.rawValue, $0.value) })
        defaults?.set(saved, forKey: Self.preference)
        restart(payload)
    }

    func vaultChanged(from old: CaseVaultPayload?, to payload: CaseVaultPayload?) {
        guard !sources.isEmpty else { return }
        if !findings.isEmpty {
            // A locked broker can delete projects. Prune IDs in that case
            // without looking at any secret values during the lock.
            let ids = Set(payload?.secrets.map(\.id) ?? [])
            var currentFindings = findings.filter { ids.contains($0.key) }
            if !sessions.isEmpty {
                let current = Dictionary((payload?.values ?? []).map { ($0.secretID, $0.value) },
                                         uniquingKeysWith: { first, _ in first })
                let previous = Dictionary((old?.values ?? []).map { ($0.secretID, $0.value) },
                                          uniquingKeysWith: { first, _ in first })
                currentFindings = currentFindings.filter { hit in
                    guard let before = previous[hit.key], let after = current[hit.key] else { return false }
                    return before.utf8.elementsEqual(after.utf8)
                }
            }
            if currentFindings != findings { findings = currentFindings }
            if findings.isEmpty { notice = nil }
        }
        restart(payload)
    }

    // Keep the checkpoints. Another record can warn again for this key,
    // but neither a timer tick nor reopening Case replays consumed bytes.
    func dismiss() {
        findings.removeAll()
        notice = nil
    }

    private func restart(_ payload: CaseVaultPayload?) {
        worker?.cancel()
        worker = nil
        guard !sessions.isEmpty, !sources.isEmpty, let home, let payload else { return }
        var initial: [CaseHistorySource: CaseHistoryReader.Positions] = [:]
        for source in sources {
            if let data = defaults?.data(forKey: Self.positionsKey(source)) {
                initial[source] = try? JSONDecoder().decode(CaseHistoryReader.Positions.self, from: data)
            }
        }
        worker = Task.detached(priority: .utility) { [weak self, enabledSince, interval, initial] in
            let matcher = CaseHistoryMatcher(payload)
            var positions = initial
            while !Task.isCancelled {
                var results: [CaseHistorySource: CaseHistoryReader.Result] = [:]
                for (source, since) in enabledSince {
                    guard !Task.isCancelled else { return }
                    let reader = CaseHistoryReader(home: home, source: source, matcher: matcher)
                    results[source] = reader.scan(from: positions[source] ?? [:], enabledSince: since)
                }
                guard !Task.isCancelled, self != nil else { return }
                await self?.receive(results, previous: positions)
                if matcher.isEmpty { return }
                positions = results.mapValues(\.positions)
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func receive(_ results: [CaseHistorySource: CaseHistoryReader.Result],
                         previous: [CaseHistorySource: CaseHistoryReader.Positions]) {
        // Cancellation is checked again after the hop. Discard both the
        // matches and offsets if Case locked or consent changed mid-pass.
        guard !Task.isCancelled, !sessions.isEmpty else { return }
        var fresh: Set<Finding> = []
        for (source, result) in results {
            if status[source] != result.status { status[source] = result.status }
            if result.positions != previous[source] ?? [:],
               let data = try? JSONEncoder().encode(result.positions) {
                defaults?.set(data, forKey: Self.positionsKey(source))
            }
            for id in result.matches {
                let hit = Finding(source: source, key: id)
                if !findings.contains(hit) { fresh.insert(hit) }
            }
        }
        guard !fresh.isEmpty else { return }
        findings.formUnion(fresh)
        guard notice == nil else { return }
        let id = UUID()
        notice = CaseHistoryNotice(id: id) { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard self?.notice?.id == id else { return }
                self?.notice = nil
            }
        }
    }
}
