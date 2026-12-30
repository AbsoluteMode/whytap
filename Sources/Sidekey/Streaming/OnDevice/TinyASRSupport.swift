import Foundation
#if WHYTAP_OWNER_TINYASR && arch(arm64)
import CryptoKit
#endif

/// The preinstalled local recognizer uses a separate ID so that package
/// upgrades and removal of the optional Parakeet model cannot retarget it.
// WHY: docs/decisions/2026-12-30-tinyasr-drop.md
enum TinyASRSupport {
    static let modelID = "tinyasr-en-ru-uk"

    static func supports(_ feature: AIFeature) -> Bool {
        feature.modelUse(on: .onDevice) == .realtimeSTT
    }

    static func languageCode(_ raw: String?) throws -> String? {
        let code = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if code.isEmpty || code == "auto" { return nil }
        let primary = String(code.prefix { $0 != "-" && $0 != "_" })
        guard ["en", "ru", "uk"].contains(primary) else {
            throw SpeechLanguageConfigurationError.unsupportedTinyASRLanguage
        }
        return primary
    }

    static func supportsLanguage(_ code: String?) -> Bool {
        do { _ = try languageCode(code); return true }
        catch { return false }
    }

    // The local slot belongs to TinyASR even if its files go missing.
    // Never start another recognizer after a failed installation.
    static var isEnabled: Bool {
        #if WHYTAP_OWNER_TINYASR && arch(arm64)
        return !isTestRun
        #else
        return false
        #endif
    }

    static var isAvailable: Bool {
        #if WHYTAP_OWNER_TINYASR && arch(arm64)
        return isEnabled && hasFiles
        #else
        return false
        #endif
    }

    #if WHYTAP_OWNER_TINYASR && arch(arm64)
    private static let isTestRun = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil
    static let modelDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/TinyASR/local", isDirectory: true)
    // TelegramMessenger/TinyASR 0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239, decompressed.
    private static let files: [String: (Int, String)] = [
        "en-ru-uk.tzf": (38_257_705, "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69"),
        "silero_vad.onnx": (2_204_103, "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"),
        "tinylid.bin": (4_443_098, "fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc"),
        "tinypar.tpar": (809_036, "0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9")
    ]

    // Files are provisioned before launch. Never hash the weights on the UI thread.
    private static let hasFiles = files.allSatisfy { name, entry in
        let url = modelDirectory.appendingPathComponent(name)
        return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == entry.0
    }

    static func verifiedDirectory() throws -> URL {
        guard hasFiles else { throw OnDeviceSpeechError.modelNotDownloaded }
        for (name, (size, digest)) in files {
            try Task.checkCancellation()
            let data = try Data(contentsOf: modelDirectory.appendingPathComponent(name), options: .mappedIfSafe)
            guard data.count == size,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
            else { throw OnDeviceSpeechError.modelLoadFailed }
        }
        return modelDirectory
    }
    #endif
}
