#if WHYTAP_OWNER_DROP_AUDIO
import ApplicationServices
import Carbon.HIToolbox
import Darwin
import Foundation

/// One opted-in local run. Nothing here starts the microphone or invokes a provider.
/// WHY: docs/decisions/2026-12-30-owner-drop-audio.md
final class OwnerDropAudio: @unchecked Sendable {
    private static let store = OwnerDropSampleStore(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".whytap-owner-local/drop-audio", isDirectory: true))
    private static let queue = DispatchQueue(label: "Whytap.OwnerDropAudio", qos: .utility)
    private let pid: pid_t
    private let model: String
    // The start check and the eventual write run in order on the same queue.
    private var permitted = false

    private init(pid: pid_t, model: String) {
        self.pid = pid
        self.model = model
    }

    @MainActor
    static func begin(session: any StreamingSessionRunning, target: pid_t?) -> OwnerDropAudio? {
        guard Bundle.main.object(forInfoDictionaryKey: "ExodiaLocalBuild") as? String == "arm64",
              Bundle.main.object(forInfoDictionaryKey: "ExodiaBuildComposition") != nil,
              let pid = target, pid > 0, pid != getpid(), !IsSecureEventInputEnabled(),
              let live = session as? DirectProviderStreamingSession,
              let context = live.sampleContext, accepts(context) else { return nil }
        let take = OwnerDropAudio(pid: pid, model: context.model)
        queue.async {
            take.permitted = store.hasBudget && take.ordinaryField()
        }
        return take
    }

    static func accepts(_ context: AIUsageContext) -> Bool {
        context.account == .elevenLabs && (context.feature == .dropFast || context.feature == .dropSmart)
    }

    @MainActor
    func finish(session: any StreamingSessionRunning, result: StreamingSessionResult) {
        guard case .transcript(let text) = result, !IsSecureEventInputEnabled(),
              let live = session as? DirectProviderStreamingSession, live.sampleIsComplete else { return }
        let pcm = live.capturedAudioPCM16()
        let language = live.sampleLanguage
        Self.queue.async { [self] in
            guard permitted, ordinaryField() else { return }
            Self.store.save(pcm: pcm, transcript: text, model: model, language: language)
        }
    }

    /// No editor content. Treat an unavailable role or an AX error as unsafe.
    private func ordinaryField() -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success,
              let role = value as? String, role != kAXSecureTextFieldSubrole else { return false }
        switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) {
        case .success:
            guard let name = value as? String else { return false }
            return name != kAXSecureTextFieldSubrole
        case .attributeUnsupported, .noValue: return true
        default: return false
        }
    }
}

/// Each byte of the separately provisioned file authorizes one pair. Never
/// create or replenish it, even if samples were moved or deleted.
struct OwnerDropSampleStore: Sendable {
    let directory: URL
    private static let limit = 100

    var hasBudget: Bool { withBudget { _, _, _ in true } }

    @discardableResult
    func save(pcm: Data, transcript: String, model: String, language: String) -> Bool {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= 20 * 1024 * 1024,
              !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return withBudget { dir, budget, remaining in
            let contents: [String: Any] = [
                "wav": TurnAudioBuffer.wav(fromPCM16: pcm),
                "transcript": transcript, "model": model, "language": language
            ]
            guard let bytes = try? PropertyListSerialization.data(fromPropertyList: contents,
                                                                   format: .binary, options: 0) else { return false }
            let name = String(format: "%03d.plist", Self.limit - remaining + 1)
            let temporary = ".partial-" + UUID().uuidString
            let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return false }
            defer { close(fd); unlinkat(dir, temporary, 0) }
            // Count before storing speech. A crash may cost a slot but can never extend the run.
            guard ftruncate(budget, off_t(remaining - 1)) == 0, fsync(budget) == 0 else { return false }
            do {
                try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: bytes)
                guard fsync(fd) == 0 else { return false }
                return renameatx_np(dir, temporary, dir, name, UInt32(RENAME_EXCL)) == 0
            } catch { return false }
        }
    }

    private func withBudget(_ operation: (Int32, Int32, Int) -> Bool) -> Bool {
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dir >= 0 else { return false }
        defer { close(dir) }
        var info = stat()
        var volume = statfs()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700,
              fstatfs(dir, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { return false }
        let fd = openat(dir, "remaining", O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, fstat(fd, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & 0o777 == 0o600, (1...Self.limit).contains(Int(info.st_size)) else { return false }
        return operation(dir, fd, Int(info.st_size))
    }
}
#endif
