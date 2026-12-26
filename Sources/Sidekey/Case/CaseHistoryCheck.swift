import Combine
import Foundation

@MainActor
final class CaseHistoryCheck: ObservableObject {
    @Published private(set) var notice: CaseHistoryNotice?

    // Notify has no copy or export path for these in-memory references.
    // Rebuild labels only during an authenticated session.
    private struct Record {
        let id = UUID()
        let timestamp = Date()
        let source: CaseHistorySource
        let key: UUID
        var read = false
    }
    private var records: [Record] = []
    private var labels: [UUID: (project: String, name: String)] = [:]
    @Published private(set) var notifications: [CaseHistoryNotice] = []
    // Notify can be cleared or disappear on quit. The per-key mark lives
    // separately on this Mac, with no name, source, timestamp or value digest.
    static let detectedIDsKey = "case.protect.detectedKeyIDs"
    @Published private(set) var detectedKeyIDs: Set<UUID>
    private var sessions: Set<UUID> = []
    private var worker: Task<Void, Never>?
    private let home: URL?
    private let defaults: UserDefaults?
    private let interval: Duration
    let settings: CaseProtectSettings
    private let launchedAt: Date
    private var events: [CaseHistorySource: CaseHistoryEvents] = [:]
    private var positions: [CaseHistorySource: CaseHistoryReader.Positions] = [:]

    private struct Scan {
        var results: [CaseHistorySource: CaseHistoryReader.Result] = [:]
        #if WHYTAP_OWNER_CASE_JOURNAL
        let startedAt = Date()
        var trigger = OwnerCaseTrigger(.poll)
        #endif
    }

    #if WHYTAP_OWNER_CASE_JOURNAL
    var ownerLog: OwnerCaseLog?
    private var initialTrigger = OwnerCaseTrigger(.unlock)

    func bannerPresented(_ id: UUID, waitedForSpace: Bool) {
        guard notice?.id == id else { return }
        ownerLog?.append(.shown(notice: id, waitedForSpace: waitedForSpace))
    }
    #endif

    private static func positionsKey(_ source: CaseHistorySource) -> String {
        "case.history.position." + source.rawValue
    }

    init(home: URL? = nil, defaults: UserDefaults? = nil,
         launchedAt: Date = Date(), interval: Duration = .seconds(15), settings: CaseProtectSettings? = nil) {
        self.settings = settings ?? CaseProtectSettings(defaults: defaults)
        self.launchedAt = launchedAt
        self.home = home
        self.defaults = defaults
        self.interval = interval
        #if WHYTAP_OWNER_CASE_JOURNAL
        if defaults === UserDefaults.standard,
           Bundle.main.object(forInfoDictionaryKey: "ExodiaLocalBuild") as? String == "arm64",
           Bundle.main.object(forInfoDictionaryKey: "ExodiaBuildComposition") != nil,
           let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
           let build = Int(version), OwnerCaseLog.shared.isEnabled {
            ownerLog = .shared
            ownerLog?.append(.start(build: build))
        }
        #endif
        detectedKeyIDs = Set((defaults?.stringArray(forKey: Self.detectedIDsKey) ?? []).compactMap(UUID.init(uuidString:)))
        for source in CaseHistorySource.allCases {
            if let data = defaults?.data(forKey: Self.positionsKey(source)) {
                positions[source] = try? JSONDecoder().decode(CaseHistoryReader.Positions.self, from: data)
            }
        }
    }

    deinit { worker?.cancel() }

    // WHY: .project-docs/decisions/2026-12-19-case-history-check.md
    // The drawer and Toolbox have separate authentication timers. A broker
    // load never counts as an unlocked session, nor does closing a drawer
    // end one. Nothing here resets the idle timer or asks for authentication.
    func unlocked(_ session: UUID, payload: CaseVaultPayload?) {
        guard sessions.insert(session).inserted, sessions.count == 1 else { return }
        #if WHYTAP_OWNER_CASE_JOURNAL
        initialTrigger = OwnerCaseTrigger(.unlock)
        #endif
        restart(payload)
    }

    func locked(_ session: UUID) {
        guard sessions.remove(session) != nil, sessions.isEmpty else { return }
        restart(nil)
        notice = nil
    }

    func protectionChanged(payload: @autoclosure () -> CaseVaultPayload?) {
        worker?.cancel()
        worker = nil
        notice = nil
        // Previously delivered Notify rows have their own read/clear lifecycle.
        guard settings.isEnabled, !sessions.isEmpty else { return }
        #if WHYTAP_OWNER_CASE_JOURNAL
        initialTrigger = OwnerCaseTrigger(.reEnabled)
        #endif
        restart(payload())
    }

    private func updateDetectedKeys(_ ids: Set<UUID>) {
        guard ids != detectedKeyIDs else { return }
        if ids.isEmpty {
            defaults?.removeObject(forKey: Self.detectedIDsKey)
        } else {
            defaults?.set(ids.map(\.uuidString), forKey: Self.detectedIDsKey)
        }
        detectedKeyIDs = ids
    }

    func vaultReset() {
        updateDetectedKeys([])
    }

    func vaultChanged(from old: CaseVaultPayload?, to payload: CaseVaultPayload?) {
        if let payload, !detectedKeyIDs.isEmpty {
            // A broker can delete projects while locked. Prune by ID alone.
            var retained = detectedKeyIDs.intersection(payload.secrets.map(\.id))
            if !sessions.isEmpty, let old {
                // A successful save has already committed. Copy, rename and
                // move change updatedAt too, so compare the actual bytes.
                let previous = Dictionary(old.values.map { ($0.secretID, $0.value) },
                                          uniquingKeysWith: { first, _ in first })
                for value in payload.values where retained.contains(value.secretID) {
                    if previous[value.secretID]?.utf8.elementsEqual(value.value.utf8) != true {
                        retained.remove(value.secretID)
                    }
                }
            }
            updateDetectedKeys(retained)
            records.removeAll { !retained.contains($0.key) }
            if let notice, !retained.contains(notice.keyID) { self.notice = nil }
        } else if payload == nil {
            // A transient reload failure must not re-arm every key.
            records.removeAll()
            notice = nil
        }
        #if WHYTAP_OWNER_CASE_JOURNAL
        if ownerLog != nil, settings.isEnabled, !sessions.isEmpty {
            initialTrigger = .change(from: old, to: payload)
        }
        #endif
        restart(payload)
    }

    func finishedPresenting(_ id: UUID) {
        if notice?.id == id { notice = nil }
    }

    func markNotificationsRead() {
        guard !sessions.isEmpty, records.contains(where: { !$0.read }) else { return }
        for index in records.indices { records[index].read = true }
        publishNotifications()
    }

    func clearNotifications() {
        records.removeAll()
        notifications = []
    }

    private func publishNotifications() {
        notifications = records.compactMap { record in
            guard let label = labels[record.key] else { return nil }
            return CaseHistoryNotice(id: record.id, keyID: record.key, source: record.source,
                                     project: label.project, name: label.name,
                                     timestamp: record.timestamp, read: record.read)
        }
    }

    private func restart(_ payload: CaseVaultPayload?) {
        worker?.cancel()
        worker = nil
        labels.removeAll()
        guard !sessions.isEmpty, let home, let payload else {
            if !notifications.isEmpty { notifications = [] }
            return
        }
        let projects = Dictionary(payload.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for key in payload.secrets {
            if let project = projects[key.projectID] { labels[key.id] = (project, key.name) }
        }
        if let notice, labels[notice.keyID]?.project != notice.project || labels[notice.keyID]?.name != notice.name {
            self.notice = nil
        }
        publishNotifications()
        guard settings.isEnabled else { return }
        let cutoff = max(launchedAt, settings.enabledSince ?? launchedAt)
        #if WHYTAP_OWNER_CASE_JOURNAL
        let firstTrigger = initialTrigger
        #endif
        worker = Task.detached(priority: .utility) { [weak self, interval, positions, events] in
            let matcher = CaseHistoryMatcher(payload)
            guard !matcher.isEmpty else { return }
            var cursors = positions
            var seen = events
            #if WHYTAP_OWNER_CASE_JOURNAL
            var trigger = firstTrigger
            #endif
            while !Task.isCancelled {
                var scan = Scan()
                #if WHYTAP_OWNER_CASE_JOURNAL
                scan.trigger = trigger
                trigger = OwnerCaseTrigger(.poll)
                #endif
                for source in CaseHistorySource.allCases {
                    guard !Task.isCancelled else { return }
                    let reader = CaseHistoryReader(home: home, source: source, matcher: matcher, launchedAt: cutoff)
                    scan.results[source] = reader.scan(from: cursors[source] ?? [:], events: seen[source] ?? .init())
                }
                guard !Task.isCancelled, self != nil else { return }
                await self?.receive(scan, payload: payload)
                cursors = scan.results.mapValues(\.positions)
                seen = scan.results.mapValues(\.events)
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func receive(_ scan: Scan, payload: CaseVaultPayload) {
        // Cancellation is checked again after the hop. Discard both the
        // matches and offsets if Case locked or the vault changed mid-pass.
        guard !Task.isCancelled, settings.isEnabled, !sessions.isEmpty else { return }
        var added: [Record] = []
        var detected = detectedKeyIDs
        for source in CaseHistorySource.allCases {
            guard let result = scan.results[source] else { continue }
            events[source] = result.events
            if result.positions != positions[source] ?? [:] {
                positions[source] = result.positions
                if let data = try? JSONEncoder().encode(result.positions) {
                    defaults?.set(data, forKey: Self.positionsKey(source))
                }
            }
            // The first source wins when multiple clients match in one pass.
            for id in result.matches.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard labels[id] != nil, detected.insert(id).inserted else { continue }
                added.append(Record(source: source, key: id))
            }
        }
        guard !added.isEmpty else { return }
        updateDetectedKeys(detected)
        // Bounded by the number of saved keys, including large projects.
        records.insert(contentsOf: added, at: 0)
        publishNotifications()
        // One banner per batch. Notify retains the other findings.
        guard notice == nil, let first = notifications.first else { return }
        #if WHYTAP_OWNER_CASE_JOURNAL
        if let ownerLog, let origin = scan.results[first.source]?.origins[first.keyID],
           let value = payload.value(for: first.keyID) {
            let sameValueKeys = payload.values.reduce(0) { count, item in
                count + (value.utf8.elementsEqual(item.value.utf8) ? 1 : 0)
            }
            ownerLog.append(.detected(notice: first.id, at: first.timestamp, source: first.source,
                                      origin: origin, scanAt: scan.startedAt, trigger: scan.trigger.reason,
                                      copiedSameKey: scan.trigger.copiedSameKey(as: first.keyID),
                                      newKeys: added.count, sameValueKeys: sameValueKeys))
        }
        #endif
        notice = first
    }
}
