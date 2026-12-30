import AppKit
import WhytapCaseKit

/// These operations use the same controllers as the corresponding switches.
/// There is no general preferences writer, arbitrary selector or key sender.
@MainActor
struct AgentPreferenceActions {
    var preferences = UserPreferencesCache.shared
    var autoStop = DropAutoStopPreferences.shared
    var typing = LayoutSwitchController.shared
    var brightness = ScreenBrightnessController.shared
    var brightnessKeys = BrightnessKeys.shared
    var recording: () -> Bool = { AppState.shared.isMeetingRecording }

    private var settings: AgentFields {
        [
            "meetingsEnabled": .bool(preferences.currentMeetingsEnabled),
            "googleEnabled": .bool(preferences.currentGoogleEnabled),
            "dropAutoStop": .bool(autoStop.isEnabled),
            "typingEnabled": .bool(typing.isEnabled),
            "typingLanguage": typing.currentLanguage.map(AppControlValue.string) ?? .null,
            "brightnessKeys": .bool(brightnessKeys.isEnabled)
        ]
    }

    private var display: AgentFields {
        brightness.refresh()
        guard let screen = brightness.display, brightness.isAvailable else { return ["available": .bool(false)] }
        func value(_ v: AppControlValue) -> AppControlValue {
            .object(["displayID": .int(Int(screen.id)), "value": v])
        }
        return ["available": .bool(true), "brightness": value(.int(Int((brightness.level * 100).rounded()))),
                "holdBrightness": value(.bool(brightness.isHoldingLevel)),
                "extraBrightness": value(.bool(brightness.isExtraOn)),
                "supportsExtra": .bool(brightness.supportsExtra)]
    }

    func perform(_ command: AgentWorkCommand, _ args: AgentFields) async throws -> AgentWorkResult {
        switch command {
        case .preferences:
            try args.check([])
            return AgentWorkResult(data: [
                "settings": .object(settings),
                "typingLanguages": .array(typing.availableLanguages.map(AppControlValue.string)),
                "agentEnabled": .bool(preferences.currentAgentEnabled),
                "how": .string("Use change_preference with key, exact expected and new value. For brightness, holdBrightness or extraBrightness use the display object as expected and a percent (0-100) or bool as value. For typingRule also give word, expected and value from always/never/default.")
            ])
        case .switchWords:
            try args.check(["word"])
            var data: AgentFields = ["alwaysCount": .int(typing.always.count), "neverCount": .int(typing.exceptions.count)]
            if args["word"] != nil {
                let word = try Self.word(args)
                data["typingRule"] = .string(rule(word))
                data["otherLayout"] = typing.counterpart(of: word).map(AppControlValue.string) ?? .null
            }
            return AgentWorkResult(data: data)
        case .display:
            try args.check([])
            return AgentWorkResult(data: display)
        case .changePreference:
            let key = try args.string("key")
            try args.check(key == "typingRule" ? ["key", "value", "expected", "word"] : ["key", "value", "expected"])
            guard let expected = args["expected"], let value = args["value"] else { throw AgentWorkError.invalid }
            switch key {
            case "typingRule": return try setRule(try Self.word(args), expected: expected, value: value)
            case "brightness", "holdBrightness", "extraBrightness":
                return try setDisplay(key, expected: expected, value: value)
            default: return try setSwitch(key, expected: expected, value: value)
            }
        default: throw AgentWorkError.invalid
        }
    }

    private func setSwitch(_ key: String, expected: AppControlValue, value: AppControlValue) throws -> AgentWorkResult {
        guard let current = settings[key] else { throw AgentWorkError.invalid }
        guard expected == current else { throw AgentWorkError.stale }
        if value == current { return Self.result(key, value, changed: false) }
        switch (key, value) {
        case ("meetingsEnabled", .bool(let on)):
            guard on || !recording() else { throw AgentWorkError.busy }
            preferences.setMeetingsEnabled(on)
        case ("googleEnabled", .bool(let on)): preferences.setGoogleEnabled(on)
        case ("dropAutoStop", .bool(let on)): autoStop.isEnabled = on
        case ("typingEnabled", .bool(let on)): typing.setEnabled(on)
        case ("typingLanguage", .string(let language)) where typing.availableLanguages.contains(language):
            typing.setLanguage(language)
        case ("brightnessKeys", .bool(let on)): brightnessKeys.setEnabled(on)
        default: throw AgentWorkError.invalid
        }
        guard settings[key] == value else { throw AgentWorkError.issue("unconfirmed", "Couldn’t verify the requested preference.") }
        return Self.result(key, value, changed: true)
    }

    private static func word(_ args: AgentFields) throws -> String {
        let word = try args.string("word", max: 200).lowercased()
        guard !word.contains(where: \.isWhitespace) else { throw AgentWorkError.invalid }
        return word
    }

    private func rule(_ word: String) -> String {
        if typing.always.contains(word) { return "always" }
        if typing.exceptions.contains(word) { return "never" }
        return "default"
    }

    private func setRule(_ word: String, expected: AppControlValue, value: AppControlValue) throws -> AgentWorkResult {
        guard expected == .string(rule(word)) else { throw AgentWorkError.stale }
        if expected == value { return Self.result("typingRule", value, changed: false) }
        switch value {
        case .string("never"): typing.addException(word)
        case .string("always"):
            guard typing.addAlways(word) else {
                throw AgentWorkError.issue("word_unavailable", "This word cannot be converted in the selected layouts.")
            }
        case .string("default"):
            if typing.always.contains(word) { typing.removeAlways(word) }
            else { typing.removeException(word) }
        default: throw AgentWorkError.invalid
        }
        let actual = rule(word)
        if value == .string("always"), actual != "always", let other = typing.counterpart(of: word)?.lowercased(),
           typing.always.contains(other) {
            return AgentWorkResult(data: ["typingRule": .string("always"), "asTyped": .string(other)], performed: true)
        }
        guard value == .string(actual) else { throw AgentWorkError.stale }
        return Self.result("typingRule", value, changed: true)
    }

    private func setDisplay(_ key: String, expected: AppControlValue, value: AppControlValue) throws -> AgentWorkResult {
        let initial = display
        guard let current = initial[key] else { throw AgentWorkError.unavailable }
        guard expected == current else { throw AgentWorkError.stale }
        guard value != current.object?["value"] else { return Self.result(key, current, changed: false) }
        switch (key, value) {
        case ("brightness", .int(let percent)) where (0...100).contains(percent):
            if brightness.isExtraOn && Double(percent) / 100 < brightness.level {
                throw AgentWorkError.issue("extra_active", "Extra brightness is active. Turn off Extra first.")
            }
            brightness.setLevel(Double(percent) / 100)
        case ("extraBrightness", .bool(let enabled)) where !enabled || brightness.supportsExtra:
            brightness.setExtra(enabled)
        case ("holdBrightness", .bool(let enabled)): brightness.setHoldingLevel(enabled)
        default: throw AgentWorkError.invalid
        }
        guard let updated = display[key], updated.object?["displayID"] == current.object?["displayID"],
              updated.object?["value"] == value else {
            throw AgentWorkError.issue("unconfirmed", "Couldn’t verify the requested display change. Read the Display tool again.")
        }
        return Self.result(key, updated, changed: true)
    }

    private static func result(_ key: String, _ value: AppControlValue, changed: Bool) -> AgentWorkResult {
        AgentWorkResult(data: [key: value, "changed": .bool(changed)], performed: changed)
    }
}
