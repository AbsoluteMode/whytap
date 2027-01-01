import SwiftUI

enum SettingsWindowTab: String, CaseIterable, Identifiable {
    /// The list of features and each feature's own screen. First, so Settings
    /// opens on it.
    // WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
    case features
    case apiAndModels
    case hotkeys
    case permissions
    case notes
    case agentMode
    case toolbox
    case notifications
    case integrations
    case backup
    case other

    var id: String { rawValue }

    /// Former tabs keep their raw ids for saved links. They resolve to the
    /// corresponding screen and never appear as selectable tabs.
    // WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
    // WHY: .project-docs/decisions/2026-11-26-notifications-in-notify.md
    static var availableCases: [SettingsWindowTab] {
        allCases.filter { $0.resolved == $0 }
    }

    /// The feature screen a former tab now opens.
    var featureScreen: AppFeature? {
        switch self {
        case .agentMode: return .agent
        case .notifications: return .notify
        case .toolbox: return .hover
        case .features, .apiAndModels, .hotkeys, .permissions, .notes, .integrations, .backup, .other:
            return nil
        }
    }

    /// The tab that actually shows this tab's settings.
    var resolved: SettingsWindowTab {
        if self == .backup { return .integrations }
        return featureScreen == nil ? self : .features
    }

    /// The common actions come first. Links keep their existing raw identifiers.
    // WHY: .project-docs/decisions/2026-12-28-settings-overview.md
    // WHY: .project-docs/decisions/2026-12-30-settings-integrations.md
    static let sidebarCases: [SettingsWindowTab] = [.features, .hotkeys, .other, .integrations, .apiAndModels, .permissions]

    /// Meetings and former tabs belong to Features. Backup belongs to Integrations.
    var sidebarHome: SettingsWindowTab {
        switch self {
        case .notes, .toolbox, .agentMode, .notifications: return .features
        case .backup: return .integrations
        case .features, .apiAndModels, .hotkeys, .permissions, .integrations, .other: return self
        }
    }

    var isInSidebar: Bool { Self.sidebarCases.contains(self) }

    static var defaultAvailable: SettingsWindowTab {
        availableCases.first ?? .features
    }

    var isAvailable: Bool {
        Self.availableCases.contains(self)
    }

    var title: String {
        switch self {
        case .features:
            return "Overview"
        // WHY: .project-docs/decisions/2026-11-24-settings-around-features.md
        // Keep the case and return adjacent for the landing catalog parser.
        // The raw id `apiAndModels` stays: links and saved selections use it.
        case .apiAndModels:
            return "Models & keys"
        case .hotkeys:
            return "Shortcuts"
        case .permissions:
            return "Permissions"
        case .notes:
            return "Past meetings"
        case .agentMode:
            return "Agents"
        case .toolbox:
            return "Hover"
        // The id stays for links; it opens Features → Notify.
        case .notifications:
            return "Notify"
        case .integrations:
            return "Integrations"
        case .backup:
            return "Backup & sync"
        // The raw id stays `other` for links (and the landing's catalog
        // parser, which wants `case` and `return` together); what is left is
        // general.
        case .other:
            return "General"
        }
    }

    var systemImageName: String {
        fallbackSystemImageName
    }

    var iconTint: Color {
        switch self {
        case .features: return Color(hexCSS: "#5469CC")
        case .apiAndModels: return Color(hexCSS: "#5469CC")
        case .hotkeys: return Color(hexCSS: "#65656D")
        case .permissions: return Color(hexCSS: "#27845A")
        case .notes: return Color(hexCSS: "#A07513")
        case .agentMode: return Color(hexCSS: "#8A50C6")
        case .toolbox: return Color(hexCSS: "#237EB0")
        case .notifications: return Color(hexCSS: "#CB4055")
        case .integrations: return Color(hexCSS: "#5E69B8")
        case .backup: return Color(hexCSS: "#27845A")
        case .other: return Color(hexCSS: "#65656D")
        }
    }

    var fallbackSystemImageName: String {
        switch self {
        case .features:
            return "square.grid.2x2"
        case .apiAndModels:
            return "key.horizontal"
        case .hotkeys:
            return "keyboard"
        case .permissions:
            return "checkmark.shield"
        case .notes:
            return "note.text"
        case .agentMode:
            return "bolt.horizontal.circle.fill"
        case .toolbox:
            return "square.grid.2x2"
        case .notifications:
            return "bell.badge"
        case .integrations:
            return "link"
        case .backup:
            return "externaldrive.badge.timemachine"
        case .other:
            return "slider.horizontal.3"
        }
    }

    var pdfResourceName: String? {
        switch self {
        case .features, .apiAndModels, .hotkeys, .permissions, .notes, .agentMode, .toolbox, .notifications, .integrations, .backup, .other:
            return nil
        }
    }
}
