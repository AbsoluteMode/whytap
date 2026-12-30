import AppKit
import AVFoundation
import Combine
import NaturalLanguage

/// Conversation, microphone, recognition request and agent job have different
/// lifetimes. Each callback checks the object it belongs to before acting.
// WHY: .project-docs/decisions/2026-12-26-agent-live.md
@MainActor
final class AgentLiveSession: ObservableObject {
    static let shared = AgentLiveSession()

    enum Phase: Equatable {
        case off, connecting, listening, hearing, transcribing, working, review, replying, muted, problem(String)

        var label: String {
            switch self {
            case .off: return "Live"
            case .connecting: return "Connecting…"
            case .listening: return "Listening"
            case .hearing: return "Listening…"
            case .transcribing: return "Finishing…"
            case .working: return "Working"
            case .review: return "Review in the island"
            case .replying: return "Speaking"
            case .muted: return "Microphone off"
            case .problem(let message): return message
            }
        }
    }

    struct Ports {
        var microphone: @MainActor () -> LiveMicrophone = { LiveMicrophoneInput() }
        var speaker: @MainActor () -> LiveSpeechOutput = { LiveSystemSpeech() }
        var permission: @MainActor () async -> Bool = {
            switch PermissionsHelper.microphoneStatus() {
            case .authorized: return true
            case .notDetermined: return await PermissionsHelper.requestMicrophone()
            default: return false
            }
        }
        var build: @MainActor (LiveUtterance) throws -> AgentRealtimeVoiceSessioning = {
            try TranscriptionSessionFactory().makeLive(audio: $0, language: PrivacyPreferences.shared.selectedLanguage?.code)
        }
        var ready: @MainActor () -> Bool = { false }
        var submit: @MainActor (String, UUID, String?) throws -> Void = { _, _, _ in throw LiveFailure.agent }
        var cancel: @MainActor (UUID) -> Void = { _ in }
        var visibility: (@MainActor (Bool) -> Void)?
        var activity: @MainActor (Bool) -> Void = { AppState.shared.agentLiveActive = $0 }
    }

    @Published private(set) var phase: Phase = .off
    @Published private(set) var partial = ""
    @Published private(set) var level = 0.0
    @Published private(set) var muted = false
    @Published private(set) var active = false
    private(set) var job: UUID?
    private(set) var session: UUID?
    private var microphoneID: UUID?
    private var current: LiveTake?
    private var pending: LiveTake?
    private var previous: String?
    private var interrupted: String?
    private var echo = ""
    private var echoUntil = ContinuousClock.now
    private var setupTask: Task<Void, Never>?
    private var finishSpeech: Task<Void, Never>?
    private var gate = LiveSpeechGate()
    private var player: LiveSpeechOutput?
    private var audio: LiveMicrophone?
    private var ports: Ports
    private var watchers: Set<AnyCancellable> = []
    private weak var owner: AgentController?
    private var panel: AgentLivePanel?
    private var language: String? = nil
    private var reviewing = false
    var canLaunch: Bool { !active && ports.ready() }

    init(ports: Ports = .init()) { self.ports = ports }

    func install(_ controller: AgentController) {
        if owner !== controller {
            owner?.liveSession = nil
            if active || phase != .off { stop() }
        }
        controller.liveSession = self
        watchers.removeAll()
        owner = controller
        ports.ready = { [weak controller] in
            controller?.canUseLive == true && AppState.shared.phase != .recording
        }
        ports.submit = { [weak controller] text, id, earlier in
            guard let controller else { throw LiveFailure.agent }
            try controller.submitLive(text, id: id, interrupted: earlier)
        }
        ports.cancel = { [weak controller] id in controller?.interruptLive(id) }
        if ports.visibility == nil {
            ports.visibility = { [weak self] show in
                guard let self else { return }
                if show {
                    if panel == nil { panel = AgentLivePanel(session: self) }
                    panel?.showLive()
                } else { panel?.orderOut(nil) }
            }
        }
        controller.responseStore.$pendingPermission.map { $0 != nil }.removeDuplicates()
            .sink { [weak self] in self?.review($0) }.store(in: &watchers)
        observeLock(DistributedNotificationCenter.default())
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification] {
            center.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.stop() }.store(in: &watchers)
        }
        // Drop and manual voice turns own their own tap. Never let one
        // utterance run both a dictation and a Live action.
        AppState.shared.$phase.removeDuplicates()
            .sink { [weak self] phase in if phase == .recording { self?.stop() } }.store(in: &watchers)
        AgentProviderStore.shared.$activeProvider.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.stop() }.store(in: &watchers)
    }

    func observeLock(_ center: NotificationCenter) {
        center.publisher(for: .init("com.apple.screenIsLocked")).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.stop() }.store(in: &watchers)
    }

    func stopIfOwned(by controller: AgentController) {
        if owner === controller, active || phase != .off { stop() }
    }

    func start() {
        guard !active else { return }
        guard ports.ready() else { fail(.agent); return }
        active = true
        session = UUID()
        ports.activity(true)
        ports.visibility?(true)
        player = ports.speaker()
        listen()
    }

    private func listen() {
        guard active, !muted, let session else { return }
        let mic = UUID()
        microphoneID = mic
        phase = .connecting
        setupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let allowed = await ports.permission()
                guard self.session == session, microphoneID == mic, !Task.isCancelled else { return }
                guard allowed else { throw LiveFailure.microphone }
                // Resolve exactly the user's selected route before opening
                // hardware. No model request is made until speech begins.
                do { pending = try LiveTake(build: ports.build) }
                catch { throw LiveFailure.route }
                let input = ports.microphone()
                audio = input
                let stream = try input.start()
                guard microphoneID == mic, !Task.isCancelled else { input.stop(); return }
                rest()
                for try await chunk in stream {
                    guard self.session == session, microphoneID == mic, !Task.isCancelled else { return }
                    try consume(chunk)
                }
                if self.session == session, microphoneID == mic, !Task.isCancelled { fail(.interrupted) }
            } catch {
                guard self.session == session, microphoneID == mic, !Task.isCancelled else { return }
                fail((error as? LiveFailure) ?? .audio)
            }
        }
    }

    private func consume(_ chunk: Data) throws {
        let events = gate.accept(chunk, playing: player?.speaking == true)
        level = gate.level
        for event in events where active && !muted {
            switch event {
            case .began:
                stopSpeaking()
                if let job {
                    interrupted = previous
                    self.job = nil
                    reviewing = false
                    ports.cancel(job)
                }
                // Start speaking again while the previous utterance drains:
                // supersede it. An unfinished sentence cannot become a job.
                current?.cancel()
                let take: LiveTake
                do { take = try pending ?? LiveTake(build: ports.build) }
                catch { throw LiveFailure.route }
                pending = nil
                current = take
                phase = .hearing
                partial = ""
                take.run { [weak self, weak take] text in
                    guard let self, let take, current === take else { return }
                    partial = String(text.suffix(140))
                } completion: { [weak self, weak take] result in
                    guard let self, let take, current === take else { return }
                    self.heard(result, take: take)
                }
            case .audio(let bytes): current?.source.push(bytes)
            case .end:
                if let current {
                    phase = .transcribing
                    current.finish()
                }
            }
        }
    }

    private func heard(_ result: StreamingSessionResult, take: LiveTake) {
        guard active, !muted, current === take else { return }
        current = nil
        partial = ""
        let text: String
        switch result {
        case .transcript(let value), .endpointDetected(let value):
            text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .failed(let error):
            if error == .localModelNoText { rest(); return }
            fail(.recognition)
            return
        case .cancelled: rest(); return
        case .degraded: fail(.recognition); return
        }
        // The stream must have been ended by our local endpoint or an
        // explicit provider endpoint. Never execute a truncated transport.
        if case .transcript = result, !take.ended { fail(.recognition); return }
        if case .endpointDetected = result { gate.reset() }
        guard !text.isEmpty else { rest(); return }
        if ContinuousClock.now < echoUntil, Self.isEcho(text, of: echo) { rest(); return }
        if Self.isStop(text) { stop(); return }
        language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        let id = UUID()
        job = id
        previous = text
        phase = .working
        do {
            try ports.submit(text, id, interrupted)
            interrupted = nil
        } catch {
            fail((error as? LiveFailure) ?? .agent)
        }
    }

    static func normalized(_ text: String) -> String {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static func isStop(_ text: String) -> Bool {
        ["стоп", "остановись", "останови разговор", "stop", "stop listening", "end conversation"].contains(normalized(text))
    }

    static func isEcho(_ text: String, of speech: String) -> Bool {
        let words = normalized(text)
        let spoken = normalized(speech)
        return (!words.isEmpty && words == spoken) ||
            (words.count >= 8 && (" " + spoken + " ").contains(" " + words + " "))
    }

    func review(_ show: Bool) {
        guard active, job != nil else { return }
        reviewing = show
        rest()
    }

    func complete(_ id: UUID, answer: String, performed: Bool, failed: Bool) {
        guard active, job == id else { return }
        job = nil
        reviewing = false
        let ru = language == "ru" || previous?.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } == true
        previous = nil
        let words: String
        if failed { words = ru ? "Не получилось. Подробности на экране." : "I couldn't finish. See the details on screen." }
        else if performed { words = ru ? "Готово." : "Done." }
        else if answer == "Shot" { words = ru ? "Снимок готов." : "Screenshot ready." }
        else { words = answer }
        guard !muted, !words.isEmpty, let player else { rest(); return }
        phase = .replying
        echo = LiveSystemSpeech.spokenPart(words) ?? ""
        echoUntil = .now.advanced(by: .seconds(45))
        player.say(words, language: failed || performed || answer == "Shot" ? language : nil)
        finishSpeech = Task { @MainActor [weak self] in
            repeat {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            } while player.speaking
            guard let self, active, !Task.isCancelled else { return }
            echoUntil = .now.advanced(by: .seconds(1))
            rest()
        }
    }

    private func rest() {
        guard active, current == nil else { return }
        phase = muted ? .muted : reviewing ? .review : job == nil ? .listening : .working
    }

    private func stopSpeaking() {
        finishSpeech?.cancel()
        finishSpeech = nil
        player?.stop()
    }

    func toggleMute() {
        guard active else { return }
        muted.toggle()
        if muted {
            stopSpeaking()
            releaseInput()
            phase = .muted
        } else { listen() }
    }

    private func releaseInput() {
        microphoneID = nil
        setupTask?.cancel()
        setupTask = nil
        audio?.stop()
        audio = nil
        current?.cancel()
        current = nil
        pending = nil
        partial = ""
        level = 0
        gate.reset()
    }

    func stop() {
        let prior = job
        job = nil
        session = nil
        active = false
        muted = false
        reviewing = false
        stopSpeaking()
        releaseInput()
        player = nil
        echo = ""
        previous = nil
        interrupted = nil
        phase = .off
        if let prior { ports.cancel(prior) }
        ports.visibility?(false)
        ports.activity(false)
    }

    private func fail(_ reason: LiveFailure) {
        stop()
        phase = .problem(reason.message)
        ports.visibility?(true)
    }
}

@MainActor
private final class LiveTake {
    let source: LiveUtterance
    private let voice: AgentRealtimeVoiceSessioning
    private var task: Task<Void, Never>?
    private(set) var ended = false

    init(build: @MainActor (LiveUtterance) throws -> AgentRealtimeVoiceSessioning) throws {
        source = LiveUtterance()
        voice = try build(source)
    }

    func run(update: @escaping @MainActor (String) -> Void, completion: @escaping @MainActor (StreamingSessionResult) -> Void) {
        voice.onTranscriptUpdate = update
        task = Task { @MainActor [voice] in
            guard !Task.isCancelled else { return }
            let result = await voice.run()
            guard !Task.isCancelled else { return }
            voice.onTranscriptUpdate = nil
            completion(result)
        }
    }

    func finish() {
        ended = true
        Task { @MainActor [voice] in await voice.stop() }
    }

    func cancel() {
        task?.cancel()
        voice.onTranscriptUpdate = nil
        source.stop()
        Task { @MainActor [voice] in await voice.cancel() }
    }
}

/// A per-request authority, checked again after each suspension and
/// discarded with the open conversation. It cannot be recreated from a UUID.
struct AgentLiveTurn: Equatable {
    private weak var owner: AgentLiveSession?
    let id: UUID
    let conversation: UUID

    @MainActor init?(_ owner: AgentLiveSession?, job: UUID) {
        guard let owner, let session = owner.session, owner.job == job else { return nil }
        self.owner = owner
        self.id = job
        self.conversation = session
    }

    @MainActor var current: Bool { owner?.job == id && owner?.session == conversation }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.conversation == rhs.conversation }
}

extension AgentRunOptions {
    @MainActor func checkLiveTurn() throws {
        if let liveTurn, !liveTurn.current { throw CancellationError() }
    }

    var liveInstructions: String {
        guard liveTurn != nil else { return "" }
        return """

        This is a live spoken turn. Answer in the speaker's language, briefly and naturally.
        Keep detailed results in the card. Never read secrets, full private messages or long
        reports aloud by default. You have no continuous video. Inspect only what the user
        actually asks about. Reuse the current object and verify the target before an effect.
        A correction supersedes the interrupted request. Never resume an interrupted send,
        retry an uncertain operation, or treat a spoken "yes" as an approval card.
        """
    }
}
