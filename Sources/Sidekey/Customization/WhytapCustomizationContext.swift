import Foundation

/// Keep discovery and the offline Dash contract here. Notify already writes a
/// local setup guide. No need to repeat its full schema on every unrelated turn.
// WHY: docs/decisions/2026-12-31-agent-answer-value.md
enum WhytapCustomizationContext {
    static var notificationInstructions: String {
        """
        For Whytap Notify scripts read the local setup guide before installing:
        \(NotifyPaths.root.appendingPathComponent("README.md").path)
        Registry: \(NotifyPaths.sources.path). Confirm the requested source, filters and access.
        Never invent a connection. Verify delivery.
        """
    }

    static var promptInstructions: String {
        """
        Whytap Dash reads passive snapshots from \(MonitorPaths.dashboards.path)/<id>.json.
        Use a stable unique id matching [A-Za-z0-9][A-Za-z0-9._-]*, excluding server-status.
        Include id, title, optional subtitle/systemImage/accentHex/preferredWidth/preferredHeight,
        updatedAt (ISO 8601 with seconds and zone), staleAfterSeconds (5...86400, default 60).
        Choose html (one responsive inline CSS/SVG document, no scripts, navigation or external
        resources, 160...10000 pt) or widgets (320...1200 × 360...1200 pt, ≤128 unique ids).
        Widget: id, kind (metric/progress/status/text/chart), title; optional value (string), unit,
        detail, progress (0...1), trendPercent, status, accentHex, ≤512 points {label,value}.
        Collect separately. Replace atomically in the same folder, private permissions, ≤2 MB.
        Show failures, missing and stale readings. Never invent zeros or claim unknown freshness.
        Preserve unrelated dashboards. Deleted ids are hidden in \(MonitorPaths.root.path)/removed-dashboards.json.
        To restore, run python3 scripts/customize.py restore-dashboard <id> --flavor prod in the checkout.

        Server status is not listed until the user sets it up. Do not create servers.json unless the user asks.
        \(MonitorPaths.servers.path): refreshSeconds (10...3600, default 15), servers (1...16)
        with id, name, group and either sshTarget (authorized SSH alias) or doppler {project,config,prefix}
        referencing prefix_HOSTNAME, prefix_USER and prefix_PASSWORD. Read-only Linux CPU/RAM/NVIDIA
        probes only. Never change servers or put credentials in files, arguments or logs.
        Keep all connection details out of source control.

        For Whytap source changes read the checkout's AGENTS.md and docs/customization/README.md.
        Run python3 scripts/customize.py discover --json then doctor --json. Test locally, keep GitHub
        Actions off. Never launch with swift run, replace production, reset grants or delete user data.
        """
    }
}
