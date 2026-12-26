import XCTest
@testable import Sidekey

/// Restoring settings resets a preference missing from the backup only when
/// the app that wrote the backup could have saved it. Keys added later keep
/// their current values.
/// WHY: .project-docs/decisions/2026-11-28-backup-keys-unknown-to-the-writer.md
@MainActor
final class BackupKeysUnknownToWriterTests: XCTestCase {
    private let googleText = "hotkeys.googleSearchTextShortcut"
    private let googleVoice = "hotkeys.googleSearchVoiceShortcut"
    private let googleGesture = "hotkeys.googleSearchVoiceGesture"
    private let agentText = "hotkeys.agentTextShortcut"
    private let hoverSlot1 = "hotkeys.hoverSlot1Shortcut"

    private func restore(_ payload: ArtifactSettingsPayload, into target: ArtifactBackupTestProfile) async throws {
        let archive = target.root.appendingPathComponent(UUID().uuidString + ".exodiabackup")
        let key = ArtifactBackupTestKeys.make()
        _ = try ArtifactBackupTestArchive.make(at: archive, key: key, entries: [
            ("settings/preferences.json", .settings, try JSONEncoder.artifactBackup.encode(payload))])
        let environment = target.environment()
        try await ArtifactBackupEngine(environment: environment).stageRestore(from: archive, key: key, sections: [.settings])
        _ = try ArtifactBackupEngine.applyPendingRestore(environment: environment)
    }

    func testLegacyAndCurrentToolboxArchivesPreserveTheRightSelection() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        let d = target.defaults
        let edge = HoverLayoutStore.edgeKey
        let legacy = HoverLayoutStore.defaultsKey
        d.set([String](), forKey: edge)
        d.set("left", forKey: "sidekey.dynamicIsland.position")
        d.set(0.83, forKey: "sidekey.dynamicIsland.edgeFraction")
        let order: [String: ConfigBackupValue] = [legacy: .strings(["notes", "settings"])]
        let oldWriters: [[String]?] = [nil, [legacy]]
        for keys in oldWriters {
            try await restore(ArtifactSettingsPayload(values: order, selectedSections: [.toolbox], knownKeys: keys), into: target)
            XCTAssertEqual(d.stringArray(forKey: edge), [])
            XCTAssertEqual(d.stringArray(forKey: legacy), ["notes", "settings"])
        }
        let keys = ConfigBackupRegistry.entries.keys.sorted()
        for selection in [["screenshot", "settings", "notes"], [String]()] {
            d.set(selection, forKey: edge)
            let captured = try ConfigBackupRegistry.capture(d)
            XCTAssertNil(captured["sidekey.dynamicIsland.position"])
            XCTAssertNil(captured["sidekey.dynamicIsland.edgeFraction"])
            let tools = captured.filter { ConfigBackupRegistry.entries[$0.key]?.section == .toolbox }
            let payload = ArtifactSettingsPayload(values: tools, selectedSections: [.toolbox], knownKeys: keys)
            let bytes = try JSONEncoder.artifactBackup.encode(payload)
            let previous = try JSONDecoder.artifactBackup.decode(PreviousSettings.self, from: bytes)
            XCTAssertEqual(previous.values, order)
            XCTAssertEqual(try JSONDecoder.artifactBackup.decode(ArtifactSettingsPayload.self, from: bytes), payload)
            d.set(["monitor"], forKey: edge)
            try await restore(payload, into: target)
            XCTAssertEqual(d.stringArray(forKey: edge), selection)
        }
        try await restore(ArtifactSettingsPayload(values: order, selectedSections: [.toolbox], knownKeys: keys), into: target)
        XCTAssertNil(d.object(forKey: edge))
        XCTAssertEqual(HoverLayoutStore(defaults: d).edgeTools, [.notes, .settings])
        XCTAssertEqual(EdgeFanPreferences(defaults: d, center: NotificationCenter()).edge, EdgeAnchor(side: .left, fraction: 0.83))
    }

    private struct PreviousSettings: Decodable {
        let values: [String: ConfigBackupValue]
    }

    func testEdgeSelectionIsValidatedLikeOtherSettings() throws {
        let key = HoverLayoutStore.edgeKey
        let payload = ArtifactSettingsPayload(values: [key: .strings([])], selectedSections: [.toolbox])
        let encoded = try JSONEncoder.artifactBackup.encode(payload)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json["values"] = [key: try XCTUnwrap(json["edgeShortcuts"])]
        let duplicate = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try JSONDecoder.artifactBackup.decode(ArtifactSettingsPayload.self, from: duplicate))
        XCTAssertThrowsError(try ArtifactSettingsPayload(values: [key: .bool(true)]).validate())
        XCTAssertThrowsError(try ArtifactSettingsPayload(values: [key: .strings([])], selectedSections: [.hotkeys]).validate())
    }

    func testLocalHistoryKeepsEdgeOutOfTheOlderValidatorAndRestoresItHere() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        let edge = HoverLayoutStore.edgeKey
        let legacy = HoverLayoutStore.defaultsKey
        let key = ArtifactBackupTestKeys.make()
        let folder = target.root.appendingPathComponent("settings", isDirectory: true)
        let previous: [String: ConfigBackupValue] = [legacy: .strings(["monitor", "settings"])]
        struct PreviousHistory: Decodable { let preferences: [String: ConfigBackupValue] }
        let choices: [[String]?] = [["settings", "notes"], [], nil]
        for choice in choices {
            var values = previous
            values[edge] = choice.map(ConfigBackupValue.strings)
            let snapshot = ConfigBackupSnapshot(reason: "Local history", preferences: values)
            let data = try JSONEncoder().encode(snapshot)
            XCTAssertEqual(try JSONDecoder().decode(PreviousHistory.self, from: data).preferences, previous)
            let sealed = try ConfigBackupArchive.seal(snapshot, key: key)
            let decoded = try ConfigBackupArchive.open(sealed, key: key)
            XCTAssertEqual(decoded, snapshot)
            let (file, group) = try BackupSettingsBlockRestore.archive(decoded, section: .toolbox,
                                                                        key: key, directory: folder)
            target.defaults.set(["help"], forKey: edge)
            let environment = target.environment()
            try await ArtifactBackupEngine(environment: environment).stageRestore(from: file, key: key, sections: [group])
            _ = try ArtifactBackupEngine.applyPendingRestore(environment: environment)
            XCTAssertEqual(target.defaults.stringArray(forKey: edge), choice)
            XCTAssertEqual(target.defaults.stringArray(forKey: legacy), ["monitor", "settings"])
            if choice != nil {
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                json["preferences"] = [edge: try XCTUnwrap(json["edgeShortcuts"])]
                let duplicate = try JSONSerialization.data(withJSONObject: json)
                XCTAssertThrowsError(try JSONDecoder().decode(ConfigBackupSnapshot.self, from: duplicate))
            }
        }
    }

    private func setGoogleShortcuts(_ defaults: UserDefaults) {
        defaults.set("google-text", forKey: googleText)
        defaults.set("google-voice", forKey: googleVoice)
        defaults.set("hold", forKey: googleGesture)
    }

    /// The reported scenario: after updating, the user sets Google Search
    /// shortcuts, then restores Hotkeys from a 2.2.27 archive. That archive
    /// could not contain them, so they stay; keys it did know are restored or
    /// reset as before.
    func testRestoringHotkeysFromA2_2_27ArchiveKeepsTheGoogleSearchShortcuts() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        setGoogleShortcuts(target.defaults)
        target.defaults.set("changed-after-backup", forKey: agentText)
        target.defaults.set("slot-after-backup", forKey: hoverSlot1)
        // Exactly what 2.2.27 wrote: schema 4, no list of known keys.
        let payload = ArtifactSettingsPayload(values: [agentText: .string("from-archive")], selectedSections: [.hotkeys])
        XCTAssertFalse(String(decoding: try JSONEncoder.artifactBackup.encode(payload), as: UTF8.self).contains("knownKeys"))

        try await restore(payload, into: target)

        XCTAssertEqual(target.defaults.string(forKey: googleText), "google-text")
        XCTAssertEqual(target.defaults.string(forKey: googleVoice), "google-voice")
        XCTAssertEqual(target.defaults.string(forKey: googleGesture), "hold")
        XCTAssertEqual(target.defaults.string(forKey: agentText), "from-archive")
        XCTAssertNil(target.defaults.string(forKey: hoverSlot1), "a key 2.2.27 knew but had no value for is reset as before")
    }

    func testLegacySettingsKeepSwitchEdgeEditAndTaskNotificationsWithAndWithoutKnownKeys() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        let d = target.defaults
        let new: [String: ConfigBackupValue] = [
            LayoutSwitchController.defaultsKey: .bool(true),
            LayoutSwitchController.languageKey: .string("uk"),
            LayoutSwitchController.exceptionsKey: .strings(["keep"]),
            LayoutSwitchController.alwaysKey: .strings(["turn"]),
            LayoutSwitchController.flipShortcutKey: .data(try JSONEncoder().encode(SwitchShortcut(keyCode: 42, command: true))),
            "hotkeys.openEdgeShortcut": .string("custom"),
            DropEditPreferences.enabledDefaultsKey: .bool(true),
            TaskStatusNotifications.enabledKey: .bool(false)
        ]
        let variant = "sidekey.preferences.selectedLanguageVariant"
        let legacyLists: [[String]?] = [nil, [variant]]
        for list in legacyLists {
            for (key, value) in new { d.set(try value.propertyListValue(), forKey: key) }
            d.set("old", forKey: variant)
            try await restore(ArtifactSettingsPayload(values: [:], knownKeys: list), into: target)
            let saved = try ConfigBackupRegistry.capture(d)
            for (key, value) in new { XCTAssertEqual(saved[key], value, key) }
            XCTAssertNil(saved[variant], "2.2.27 already knew this setting")
        }
        try await restore(ArtifactSettingsPayload(values: [:], knownKeys: Array(new.keys)), into: target)
        for key in new.keys { XCTAssertNil(d.object(forKey: key), key) }
    }

    /// An archive from an app that knew the Google keys and had no value for
    /// them resets them, like any other key it knew.
    func testArchiveWhoseWriterKnewTheKeysResetsThem() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        setGoogleShortcuts(target.defaults)
        let payload = ArtifactSettingsPayload(values: [:], selectedSections: [.hotkeys],
                                              knownKeys: ConfigBackupRegistry.entries.keys.sorted())
        try await restore(payload, into: target)
        XCTAssertNil(target.defaults.string(forKey: googleText))
        XCTAssertNil(target.defaults.string(forKey: googleVoice))
        XCTAssertNil(target.defaults.string(forKey: googleGesture))
    }

    /// The Subtitles engine decides where subtitle audio goes: an archive from
    /// 2.2.27 cannot change it, one whose writer knew the setting restores it
    /// (a missing value included), and App defaults resets it.
    func testTheSubtitlesEngineChoiceFollowsTheSameRule() async throws {
        let engine = SubtitleAudioTranslate.Choice.defaultsKey
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        target.defaults.set("soniox", forKey: engine)
        try await restore(ArtifactSettingsPayload(values: [:], selectedSections: [.models]), into: target)
        XCTAssertEqual(target.defaults.string(forKey: engine), "soniox", "a 2.2.27 archive keeps this Mac's engine")
        try await restore(ArtifactSettingsPayload(values: [engine: .string("openAI")], selectedSections: [.models],
                                                  knownKeys: ConfigBackupRegistry.entries.keys.sorted()), into: target)
        XCTAssertEqual(target.defaults.string(forKey: engine), "openAI")
        try await restore(ArtifactSettingsPayload(values: [:], selectedSections: [.models],
                                                  knownKeys: ConfigBackupRegistry.entries.keys.sorted()), into: target)
        XCTAssertNil(target.defaults.string(forKey: engine), "a writer that knew it and had none restores none")
    }

    func testRestoringAgentPreferencesFromA2_2_27ArchiveKeepsTheHarness() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        let harness = AgentProviderStore.key
        let allowActions = "agent.opencode.allowActions"
        target.defaults.set(CLIProviderID.codex.rawValue, forKey: harness)
        target.defaults.set(true, forKey: allowActions)

        let legacy = ArtifactSettingsPayload(values: [allowActions: .bool(false)], selectedSections: [.agents])
        try await restore(legacy, into: target)
        XCTAssertEqual(target.defaults.string(forKey: harness), CLIProviderID.codex.rawValue)
        XCTAssertEqual(target.defaults.object(forKey: allowActions) as? Bool, false)

        let current = ArtifactSettingsPayload(values: [:], selectedSections: [.agents], knownKeys: [harness])
        try await restore(current, into: target)
        XCTAssertNil(target.defaults.string(forKey: harness))
    }

    /// Integrations the user switched off for the Agent stay off after
    /// restoring Agent preferences from an archive that predates the switches.
    func testRestoringAgentPreferencesFromA2_2_27ArchiveKeepsIntegrationsSwitchedOff() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        let claude = "agent.claude.disabledIntegrations", codex = "agent.codex.disabledIntegrations"
        target.defaults.set(["gmail"], forKey: claude)
        target.defaults.set(["linear", "slack"], forKey: codex)

        let legacy = ArtifactSettingsPayload(values: [:], selectedSections: [.agents])
        try await restore(legacy, into: target)
        XCTAssertEqual(target.defaults.stringArray(forKey: claude), ["gmail"])
        XCTAssertEqual(target.defaults.stringArray(forKey: codex), ["linear", "slack"])

        let current = ArtifactSettingsPayload(values: [:], selectedSections: [.agents], knownKeys: [claude, codex])
        try await restore(current, into: target)
        XCTAssertNil(target.defaults.stringArray(forKey: claude), "a writer that knew the switches and had none restores none")
        XCTAssertNil(target.defaults.stringArray(forKey: codex))
    }

    /// The class, not one instance: any key missing from the writer's list
    /// keeps its value, so later additions need no new exception.
    func testAnyKeyTheWriterDidNotKnowKeepsItsValue() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        target.defaults.set("slot-now", forKey: hoverSlot1)
        target.defaults.set("agent-now", forKey: agentText)
        let known = ConfigBackupRegistry.entries.keys.filter { $0 != hoverSlot1 }.sorted()
        let payload = ArtifactSettingsPayload(values: [:], selectedSections: [.hotkeys], knownKeys: known)
        try await restore(payload, into: target)
        XCTAssertEqual(target.defaults.string(forKey: hoverSlot1), "slot-now")
        XCTAssertNil(target.defaults.string(forKey: agentText))
    }

    /// Backups written now list their known keys: restoring one from a Mac
    /// where the Google shortcuts were never set resets them on this Mac.
    func testANewBackupCarriesItsKnownKeys() async throws {
        let source = try ArtifactBackupTestProfile(), target = try ArtifactBackupTestProfile()
        defer { source.tearDown(); target.tearDown() }
        source.defaults.set("agent-source", forKey: agentText)
        setGoogleShortcuts(target.defaults)
        let file = source.root.appendingPathComponent("new.exodiabackup"), key = ArtifactBackupTestKeys.make()
        _ = try await ArtifactBackupEngine(environment: source.environment()).createArchive(at: file, key: key, sections: [.settings])
        let environment = target.environment()
        try await ArtifactBackupEngine(environment: environment).stageRestore(from: file, key: key, sections: [.settings])
        _ = try ArtifactBackupEngine.applyPendingRestore(environment: environment)
        XCTAssertEqual(target.defaults.string(forKey: agentText), "agent-source")
        XCTAssertNil(target.defaults.string(forKey: googleText))
    }

    /// Settings history: a Hotkeys snapshot taken by 2.2.27 keeps the Google
    /// shortcuts, while "App defaults" still resets every hotkey.
    func testSettingsHistoryBlockFromAnOlderSnapshotKeepsNewKeysAndDefaultsResetThem() async throws {
        let target = try ArtifactBackupTestProfile()
        defer { target.tearDown() }
        setGoogleShortcuts(target.defaults)
        let key = ArtifactBackupTestKeys.make()
        let folder = target.root.appendingPathComponent("settings", isDirectory: true)
        var old = ConfigBackupSnapshot(reason: "2.2.27", preferences: [agentText: .string("old")])
        old.knownKeys = nil
        let decoded = try JSONDecoder().decode(ConfigBackupSnapshot.self, from: try JSONEncoder().encode(old))
        XCTAssertNil(decoded.knownKeys, "a snapshot saved without the list decodes without it")

        let environment = target.environment()
        let (oldFile, group) = try BackupSettingsBlockRestore.archive(decoded, section: .hotkeys, key: key, directory: folder)
        try await ArtifactBackupEngine(environment: environment).stageRestore(from: oldFile, key: key, sections: [group])
        _ = try ArtifactBackupEngine.applyPendingRestore(environment: environment)
        XCTAssertEqual(target.defaults.string(forKey: agentText), "old")
        XCTAssertEqual(target.defaults.string(forKey: googleText), "google-text")

        let defaultsSnapshot = ConfigBackupSnapshot(reason: "App defaults", preferences: [:])
        let (resetFile, resetGroup) = try BackupSettingsBlockRestore.archive(defaultsSnapshot, section: .hotkeys, key: key, directory: folder)
        try await ArtifactBackupEngine(environment: environment).stageRestore(from: resetFile, key: key, sections: [resetGroup])
        _ = try ArtifactBackupEngine.applyPendingRestore(environment: environment)
        XCTAssertNil(target.defaults.string(forKey: agentText))
        XCTAssertNil(target.defaults.string(forKey: googleText))
    }
}
