import CryptoKit
import Foundation

// WHY: .project-docs/decisions/2026-12-15-local-text.md
struct LocalTextModel: Equatable, Sendable {
    let name: String
    let revision: String
    let size: Int64
    let sha256: String

    static let compact = Self(
        name: "Qwen3.5-2B", revision: "f6d5376be1edb4d416d56da11e5397a961aca8ae",
        size: 1_280_835_840, sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223"
    )
    static let standard = Self(
        name: "Qwen3.5-4B", revision: "e87f176479d0855a907a41277aca2f8ee7a09523",
        size: 2_740_937_888, sha256: "00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4"
    )

    static func recommended(memory: UInt64) -> Self {
        memory < 16 * 1_073_741_824 ? .compact : .standard
    }
    static let current = recommended(memory: ProcessInfo.processInfo.physicalMemory)
    static var supported: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    var fileName: String { "\(name)-Q4_K_M.gguf" }
    var downloadURL: URL {
        URL(string: "https://huggingface.co/unsloth/\(name)-GGUF/resolve/\(revision)/\(fileName)")!
    }
    var file: URL {
        URL.applicationSupportDirectory.appending(path: "Sidekey/LocalText/\(fileName)")
    }

    var isInstalled: Bool {
        guard Self.supported else { return false }
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return (attributes?[.size] as? NSNumber)?.int64Value == size
    }

    func verify(_ url: URL) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw LocalTextError.invalidFile }
        defer { try? handle.close() }
        // URL resource values may describe an earlier download at this path.
        guard try handle.seekToEnd() == UInt64(size) else { throw LocalTextError.invalidFile }
        try handle.seek(toOffset: 0)
        var hash = SHA256()
        while let block = try autoreleasepool(invoking: { try handle.read(upToCount: 4 * 1024 * 1024) }),
              !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else { throw LocalTextError.invalidFile }
    }
}

enum LocalTextError: LocalizedError {
    case invalidFile, busy, tooLong, failed, diskSpace

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "Download the text model again in Keys & models → API keys → On this Mac."
        case .busy: return "This Mac is under load. Try again when it cools down or has more memory."
        case .tooLong: return "Too much text for this local model. Try a shorter request."
        case .failed: return "Local processing failed. Try again."
        case .diskSpace: return "Free up space on this Mac and try again."
        }
    }
}
