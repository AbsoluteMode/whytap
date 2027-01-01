import Foundation
import WhytapCaseKit

@MainActor
enum AgentDashboard {
    /// Case's protected notices are a different collection. Never return
    /// them, follow links from a notification, or mark unrelated items read.
    static func notifications(_ args: AgentFields, hub: LocalNotificationHub) throws -> AgentWorkResult {
        if args["dismiss"] != nil {
            try args.check(["dismiss"])
            let id = try args.string("dismiss")
            guard hub.current?.id == id else { throw AgentWorkError.stale }
            hub.dismiss(id: id)
            guard hub.current?.id != id else { throw AgentWorkError.busy }
            return AgentWorkResult(data: ["dismissed": .bool(true)], performed: true)
        }
        try args.check(["limit", "id"])
        let limit = try args.number("limit", in: 1...20, default: 5)
        let id = try args["id"].map { _ in try args.string("id") }
        var recent = hub.history
        if let current = hub.current, !recent.contains(where: { $0.id == current.id }) {
            recent.insert(current, at: 0)
        }
        let selected = recent.filter { id == nil || $0.id == id }.prefix(limit)
        if id != nil && selected.isEmpty { throw AgentWorkError.expired }
        let rows = selected.map { item -> AppControlValue in
            .object(["id": .string(item.id), "source": .string(String(item.sourceName.prefix(120))),
                     "title": .string(String(item.title.prefix(240))),
                     "body": .string(String(item.body.prefix(id == nil ? 500 : 6000))),
                     "date": .string(ISO8601DateFormatter().string(from: item.timestamp)),
                     "read": .bool(item.read), "showing": .bool(hub.current?.id == item.id)])
        }
        return AgentWorkResult(data: ["items": .array(rows)])
    }

    static func monitor(_ args: AgentFields, store: MonitorStore) async throws -> AgentWorkResult {
        try args.check(["id", "metric"])
        let id = try args["id"].map { _ in try args.string("id", max: 120) }
        let metric = try args["metric"].map { _ in try args.string("metric", max: 240) }
        await store.reloadFiles()
        guard let id else {
            guard metric == nil else { throw AgentWorkError.invalid }
            var rows = store.dashboards.prefix(100).map { dashboard -> AppControlValue in
                .object(["id": .string(dashboard.id), "title": .string(dashboard.title),
                         "freshness": .string(dashboard.freshness(at: Date()).rawValue)])
            }
            if store.serverStatusListed, !store.serverStatusRemoved {
                rows.append(.object(["id": .string(MonitorStore.serverStatusID), "title": .string("Server status")]))
            }
            return AgentWorkResult(data: ["dashboards": .array(rows),
                                         "partial": .bool(store.dashboardError != nil || store.serverError != nil)])
        }
        if id == MonitorStore.serverStatusID {
            guard metric == nil, store.serverStatusListed, !store.serverStatusRemoved, store.serverError == nil else {
                throw AgentWorkError.unavailable
            }
            try Task.checkCancellation()
            _ = await store.refreshServers()
            try Task.checkCancellation()
            // Read only the UI's metrics. Hostnames, SSH arguments, paths,
            // credentials and the raw configuration are not model results.
            let rows = store.readings.prefix(50).map { reading -> AppControlValue in
                var fields: AgentFields = ["name": .string(reading.server.name),
                    "status": .string(reading.status(at: Date(), staleAfter: store.refreshSeconds * 2))]
                if let metrics = reading.metrics {
                    fields["cpuPercent"] = .double(metrics.cpuPercent)
                    fields["memoryUsedBytes"] = .double(metrics.memoryUsedBytes)
                    fields["memoryTotalBytes"] = .double(metrics.memoryTotalBytes)
                    fields["load1"] = .double(metrics.load1)
                }
                return .object(fields)
            }
            return AgentWorkResult(data: ["readings": .array(rows)])
        }
        guard let dashboard = store.dashboards.first(where: { $0.id == id }) else { throw AgentWorkError.expired }
        let selected = dashboard.widgets.filter { metric == nil || $0.id == metric || $0.title == metric }
        if metric != nil && selected.count != 1 { throw AgentWorkError.issue("unknown_metric", "Select one metric by its exact id.") }
        let values = selected.prefix(30).map { item -> AppControlValue in
            var fields: AgentFields = ["id": .string(item.id), "title": .string(item.title)]
            if let value = item.value { fields["value"] = .string(String(value.prefix(250))) }
            if let text = item.detail { fields["detail"] = .string(String(text.prefix(metric == nil ? 220 : 2000))) }
            if let unit = item.unit { fields["unit"] = .string(unit) }
            if let status = item.status { fields["status"] = .string(status) }
            if let progress = item.progress { fields["progress"] = .double(progress) }
            if let trend = item.trendPercent { fields["trendPercent"] = .double(trend) }
            if let points = item.points {
                fields["recent"] = .array(points.suffix(metric == nil ? 1 : 30).map {
                    .object(["label": .string($0.label), "value": .double($0.value)])
                })
            }
            return .object(fields)
        }
        return AgentWorkResult(data: ["title": .string(dashboard.title),
            "freshness": .string(dashboard.freshness(at: Date()).rawValue), "metrics": .array(values),
            "more": .bool(values.count < selected.count)])
    }

    static func costs(_ args: AgentFields, store: AIUsageStore, now: Date = Date()) async throws -> AgentWorkResult {
        try args.check(["days"])
        let days = try args.number("days", in: 1...366, default: 1)
        let calendar = Calendar.current
        guard let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) else {
            throw AgentWorkError.invalid
        }
        let events = try await store.events(from: start, to: now)
        let groups = Dictionary(grouping: events) { event in
            let account: ProviderAccount? = event.context.account
            return [event.context.feature.rawValue, account?.storageID ?? "local", event.currency.rawValue,
             event.amount == nil ? "unavailable" : event.basis.rawValue].joined(separator: "/")
        }
        let rows = groups.keys.sorted().map { key -> AppControlValue in
            let items = groups[key] ?? []
            let amounts = items.compactMap(\.amount)
            return .object(["feature/provider/currency/basis": .string(key), "count": .int(items.count),
                            "amount": amounts.isEmpty ? .null : .double(amounts.reduce(0, +))])
        }
        return AgentWorkResult(data: ["localCalendarDays": .int(days), "groups": .array(rows),
            "scope": .string("Recorded usage on this Mac. Keep estimates and credits separate. Missing prices are not zero.")])
    }
}
