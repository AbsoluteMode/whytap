import AppKit
import SwiftUI

// WHY: docs/decisions/2026-12-29-settings-icons.md
enum SettingsIcon: String, CaseIterable {
    case dictate, translate, ask, search
    case meetingNotes = "meeting-notes"
    case subtitles, calendar, todo
    case typing, history, screenshot, brightness
    case caseVault = "case"
    case notifications, dashboards
    case edgeTools = "edge-tools"
    case overview, shortcuts, general, models, permissions
    case whytap, github, help

    @MainActor private static var cache: [URL: NSImage] = [:]

    private static let directory: URL? = {
        #if DEBUG
        // SwiftPM's offscreen UI tests run without a packaged app.
        if Bundle.main.bundleURL.pathExtension != "app" {
            return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../Resources/SettingsIcons", isDirectory: true).standardizedFileURL
        }
        #endif
        return Bundle.main.resourceURL?.appendingPathComponent("SettingsIcons", isDirectory: true)
    }()

    @MainActor
    func image(for scheme: ColorScheme, in directory: URL? = Self.directory) -> NSImage? {
        guard let directory else { return nil }
        let url = directory
            .appendingPathComponent(scheme == .dark ? "Dark" : "Light", isDirectory: true)
            .appendingPathComponent(rawValue + ".pdf", isDirectory: false)
        if let cached = Self.cache[url] { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        Self.cache[url] = image
        return image
    }
}

extension AppFeature {
    var settingsIcon: SettingsIcon {
        switch self {
        case .drop: .dictate
        case .agent: .ask
        case .meetings: .meetingNotes
        case .googleSearch: .search
        case .layoutSwitch: .typing
        case .translateSubtitles: .translate
        case .screenshots: .screenshot
        case .history: .history
        case .display: .brightness
        case .todo: .todo
        case .calendar: .calendar
        case .caseVault: .caseVault
        case .hover: .edgeTools
        case .notify: .notifications
        case .monitor: .dashboards
        }
    }
}

extension SettingsPage {
    var settingsIcon: SettingsIcon? {
        switch self {
        case .feature(let feature): feature.settingsIcon
        case .subtitles: .subtitles
        case .outputLanguage: .translate
        case .edgeShortcuts: .edgeTools
        case .tab(let tab): tab.sidebarIcon
        case .models: .models
        case .help: .help
        case .words: nil
        }
    }
}

extension HoverTool {
    var settingsIcon: SettingsIcon? {
        SettingsPage.destination(for: self)?.settingsIcon
    }
}

extension SettingsWindowTab {
    var sidebarIcon: SettingsIcon? {
        switch self {
        case .features: .overview
        case .apiAndModels: .models
        case .permissions: .permissions
        case .hotkeys: .shortcuts
        case .other: .general
        case .notes, .agentMode, .toolbox, .notifications, .integrations, .backup: nil
        }
    }
}

struct SettingsIconView: View {
    let icon: SettingsIcon?
    let size: CGFloat
    let fallback: String
    var renderingMode: Image.TemplateRenderingMode = .original
    @Environment(\.colorScheme) private var colorScheme

    static func tool(_ tool: HoverTool) -> Self {
        Self(icon: tool.settingsIcon, size: 22, fallback: HoverToolRegistry.info(for: tool).sfSymbol)
    }

    var body: some View {
        Group {
            if let image = icon?.image(for: colorScheme) {
                Image(nsImage: image)
                    .renderingMode(renderingMode)
                    .resizable()
                    .scaledToFit()
                    .rotationEffect(.degrees(icon == .models ? -45 : 0))
            } else {
                Image(systemName: fallback)
                    .font(.system(size: size * 0.72))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
