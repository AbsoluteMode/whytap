import XCTest
@testable import Sidekey

final class ConfigBackupRegistryTests: XCTestCase {
    @MainActor
    func testVocabularyAndSwitchListsSurviveSnapshotsAndArchiveRestoreAtCountBoundaries() async throws {
        let source = try ArtifactBackupTestProfile(), target = try ArtifactBackupTestProfile()
        defer { source.tearDown(); target.tearDown() }
        let key = ArtifactBackupTestKeys.make()
        let lists = [VocabularyCache.defaultsKey, LayoutSwitchController.exceptionsKey, LayoutSwitchController.alwaysKey]
        for count in [256, 257, VocabularyCache.maxTermCount] {
            for (index, name) in lists.enumerated() {
                source.defaults.set((0..<count).map { "word-\(index)-\($0)" }, forKey: name)
            }
            let values = try ConfigBackupRegistry.capture(source.defaults)
            let snapshot = ConfigBackupSnapshot(reason: "test", preferences: values)
            let encoded = try ConfigBackupArchive.seal(snapshot, key: key)
            XCTAssertEqual(try ConfigBackupArchive.open(encoded, key: key).preferences, values)

            let file = source.root.appendingPathComponent("settings-\(count).exodiabackup")
            _ = try await ArtifactBackupEngine(environment: source.environment())
                .createArchive(at: file, key: key, sections: [.settings])
            let environment = target.environment()
            try await ArtifactBackupEngine(environment: environment).stageRestore(from: file, key: key, sections: [.settings])
            _ = try ArtifactBackupEngine.applyPendingRestore(environment: environment)
            for name in lists {
                XCTAssertEqual(target.defaults.stringArray(forKey: name), source.defaults.stringArray(forKey: name))
            }
        }
        let larger = ConfigBackupValue.strings((0...VocabularyCache.maxTermCount).map { "word-\($0)" })
        XCTAssertThrowsError(try ConfigBackupRegistry.validate([VocabularyCache.defaultsKey: larger]))
        XCTAssertNoThrow(try ConfigBackupRegistry.validate([LayoutSwitchController.alwaysKey: larger,
                                                            LayoutSwitchController.exceptionsKey: larger]))
        XCTAssertThrowsError(try ConfigBackupRegistry.validate(["sidekey.b2b.hover.layout": larger]))
    }

    func testSwitchShortcutNeverTriggersRoutingRepairOrChangesItsPreservedCopy() throws {
        let profile = try ArtifactBackupTestProfile()
        defer { profile.tearDown() }
        let d = profile.defaults
        let shortcut = LayoutSwitchController.flipShortcutKey
        let original = Data([11])
        d.set(original, forKey: ConfigBackupRegistry.aiRoutingPreservedKey)
        for data in [try JSONEncoder().encode(SwitchShortcut(keyCode: 42, command: true)), Data([0xff])] {
            d.set(data, forKey: shortcut)
            var warnings = [String]()
            let values = try ConfigBackupRegistry.capture(d, warnings: &warnings)
            XCTAssertTrue(warnings.isEmpty)
            XCTAssertEqual(values[shortcut], .data(data))
            XCTAssertEqual(try values[ConfigBackupRegistry.aiRoutingPreservedKey]?.propertyListValue() as? Data, original)
            d.removeObject(forKey: shortcut)
            try ConfigBackupRegistry.apply(values, sections: [.hotkeys], to: d)
            XCTAssertEqual(d.data(forKey: shortcut), data)
        }
        XCTAssertThrowsError(try ConfigBackupRegistry.validate([shortcut: .data(Data(count: 262_145))]))
        XCTAssertThrowsError(try ConfigBackupRegistry.validate([ConfigBackupRegistry.aiRoutingKey: .data(Data([0xff]))]))
    }

    func testOnlySelectedBlockIsRestoredAndItsAbsentValuesReturnToDefaults() throws {
        let suite = "ConfigBackupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("deepgram", forKey: "sidekey.models.byokProvider")
        defaults.set("stale-model", forKey: "sidekey.models.openRouterModel")
        defaults.set(false, forKey: "com.sidekey.volumeduck.enabled")
        defaults.set("keep", forKey: "SUFeedURL")
        try ConfigBackupRegistry.apply(["sidekey.models.byokProvider": .string("soniox")], sections: [.models], to: defaults)
        XCTAssertEqual(defaults.string(forKey: "sidekey.models.byokProvider"), "soniox")
        XCTAssertNil(defaults.object(forKey: "sidekey.models.openRouterModel"))
        XCTAssertEqual(defaults.object(forKey: "com.sidekey.volumeduck.enabled") as? Bool, false)
        XCTAssertEqual(defaults.string(forKey: "SUFeedURL"), "keep")
    }

    func testOlderPlayerPreferenceIsAcceptedButNeverRestoredCapturedOrSynced() throws {
        let suite = "ConfigBackupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let retired = "com.sidekey.nowplaying.enabled"
        let duck = "com.sidekey.volumeduck.enabled"
        let values: [String: ConfigBackupValue] = [retired: .bool(true), duck: .bool(true)]
        let payload = ArtifactSettingsPayload(values: values, selectedSections: [.other])
        try payload.validate()
        try ConfigBackupRegistry.apply(values, sections: [.other], to: defaults)
        XCTAssertNil(defaults.object(forKey: retired))
        XCTAssertTrue(defaults.bool(forKey: duck))
        defaults.set(true, forKey: retired)
        XCTAssertNil(try ConfigBackupRegistry.capture(defaults)[retired])
        XCTAssertFalse(SettingsSyncItem.syncsPreference(retired))
        XCTAssertThrowsError(try ConfigBackupRegistry.validate([retired: .string("invalid")]))
        XCTAssertThrowsError(try ArtifactSettingsPayload(values: [retired: .bool(true)],
                                                         selectedSections: [.models]).validate())
    }

    func testUnknownPreferencesCredentialAccountsAndWrongTypesRejectBeforeMutation() throws {
        XCTAssertThrowsError(try ConfigBackupRegistry.validate(["SUFeedURL": .string("https://example.com")]))
        XCTAssertThrowsError(try ConfigBackupRegistry.validate(["sidekey.models.byokProvider": .bool(true)]))
        XCTAssertThrowsError(try ConfigBackupRegistry.validate([:], credentials: ["arbitrary.secret": "synthetic"]))
        let suite = "ConfigBackupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("soniox", forKey: "sidekey.models.byokProvider")
        XCTAssertThrowsError(try ConfigBackupRegistry.apply(["SUFeedURL": .string("bad")], sections: [.models], to: defaults))
        XCTAssertEqual(defaults.string(forKey: "sidekey.models.byokProvider"), "soniox")
    }

    func testCaptureExcludesBookmarksUpdaterStateAndUnrelatedSecrets() throws {
        let suite = "ConfigBackupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "com.sidekey.volumeduck.enabled")
        defaults.set("synthetic", forKey: "unrelated.api_key")
        defaults.set(Data([1, 2]), forKey: "configBackup.folderBookmark")
        defaults.set(true, forKey: "SUEnableAutomaticChecks")
        XCTAssertEqual(try ConfigBackupRegistry.capture(defaults), ["com.sidekey.volumeduck.enabled": .bool(true)])
    }
    func testCurrentMeetingLanguageAndBrightnessPreferenceTypesArePreserved() throws {
        let suite = "ConfigBackupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("ru", forKey: "com.sidekey.meetings.preferredLanguage")
        defaults.set(true, forKey: "sidekey.preferences.brightnessKeys")
        let captured = try ConfigBackupRegistry.capture(defaults)
        XCTAssertEqual(captured["com.sidekey.meetings.preferredLanguage"], .string("ru"))
        XCTAssertEqual(captured["sidekey.preferences.brightnessKeys"], .bool(true))
        try ConfigBackupRegistry.apply(captured, sections: [.models], to: defaults)
        XCTAssertEqual(defaults.string(forKey: "com.sidekey.meetings.preferredLanguage"), "ru")
    }

    func testPerSourceNotificationSoundsSurviveSettingsBackupAndRestore() throws {
        let suite = "ConfigBackupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sounds = ["builtin.meeting-ready": "glass", "fixture": "none"]
        defaults.set(sounds, forKey: "notifications.sourceSounds")
        let captured = try ConfigBackupRegistry.capture(defaults)
        defaults.removeObject(forKey: "notifications.sourceSounds")
        try ConfigBackupRegistry.apply(captured, sections: [.other], to: defaults)
        XCTAssertEqual(defaults.dictionary(forKey: "notifications.sourceSounds") as? [String: String], sounds)
    }

}
