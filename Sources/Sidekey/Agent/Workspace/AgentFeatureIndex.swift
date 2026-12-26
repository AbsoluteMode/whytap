import Foundation
import WhytapCaseKit

/// Exhaustive switches keep new Whytap features visible at this boundary.
enum AgentFeatureIndex {
    static func operations(_ feature: AppFeature) -> [String] {
        switch feature {
        case .drop: return ["get_settings", "set_setting", "vocab_add", "vocab_remove", "filler_add", "filler_remove",
                            "preferences", "change_preference", "history_search", "draft_edit"]
        case .agent: return ["objects", "draft", "draft_read", "draft_edit", "draft_copy", "get_state", "list_models",
                             "set_model", "list_providers", "set_provider", "costs", "permissions", "permission_open", "app_locate",
                             "mac_open", "mac_inspect", "mac_action"]
        case .meetings: return ["meetings_search", "meeting_get", "meeting_transcript", "meeting_open", "recording", "meeting_draft", "meeting_save", "draft_edit"]
        case .googleSearch: return ["google", "preferences", "change_preference"]
        case .layoutSwitch: return ["switch_words", "preferences", "change_preference"]
        case .translateSubtitles: return ["translate", "subtitles", "get_settings", "set_setting"]
        case .screenshots: return ["shot_capture", "shot_read", "shot_edit", "shot_export", "clipboard_read", "history_read"]
        case .history: return ["clipboard_read", "history_search", "history_read", "draft_edit", "draft_copy"]
        case .display: return ["display", "change_preference"]
        case .todo: return ["todo_add", "todo_list", "todo_update", "todo_log"]
        case .calendar: return ["calendar", "calendar_save"]
        case .caseVault: return ["case_list_keys", "case_list_projects", "case_create_project", "case_open_key_form", "case_delete_projects"]
        case .hover: return ["toolbox_get", "toolbox_set", "hotkeys_get", "hotkey_set", "change_preference"]
        case .notify: return ["notifications"]
        case .monitor: return ["monitor"]
        }
    }

    static func purpose(_ tool: HoverTool) -> String {
        switch tool {
        case .dropMode: return "Use whytap_set_setting with dropMode"
        case .meetingRecord: return "Use whytap_recording"
        case .subtitles: return "Use whytap_subtitles"
        case .screenshot: return "Use whytap_shot_capture for a result, whytap_show for manual selection"
        case .quit: return "Manual Quit only"
        case .clipboard, .notifs, .vocab, .caseVault, .filler, .inputLang, .outputLang, .hotkeys, .notes,
             .monitor, .brightness, .tasks, .calendar, .translate, .settings, .help, .layoutSwitch:
            return "whytap_show"
        }
    }

    @MainActor static var index: AgentFields {
        let features = AppFeature.allCases.map { feature in
            AppControlValue.object(["feature": .string(feature.rawValue),
                "name": .string(FeatureCatalog.info(for: feature).name),
                "operations": .array(operations(feature).map { .string($0.hasPrefix("case_") ? $0 : "whytap_" + $0) })])
        }
        let tools = HoverTool.allCases.map { tool in
            AppControlValue.object(["tool": .string(tool.rawValue), "title": .string(HoverToolRegistry.info(for: tool).title),
                                    "action": .string(purpose(tool))])
        }
        return ["features": .array(features), "tools": .array(tools),
                "settings": .array(SettingsWindowTab.allCases.map { .string($0.rawValue) })]
    }
}
