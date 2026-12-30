import AppKit
import Carbon.HIToolbox
import Combine
import os.log

/// One explicit share, one display and one Agent route. No video files or
/// background model calls. Only the active Live request can take a batch.
// WHY: .project-docs/decisions/2026-12-26-agent-live.md
@MainActor
final class LiveScreen: ObservableObject {
    private static let log = OSLog(subsystem: "com.rootwise.sidekey", category: "agent")
    enum End: String {
        case screen, session, context, voice, composer, timeout, foreground, policy, oneShot
    }

    struct Route: Equatable {
        let provider: OpenCodeModelProvider
        let model: String?
        let pin: String?
        let allowsActions: Bool

        init(_ options: AgentRunOptions) {
            provider = options.openCodeProvider
            model = options.model
            pin = options.openRouterProvider
            allowsActions = options.allowActions && options.onlyTools == nil && options.codexReadOnly == nil
        }
    }

    enum State: Equatable {
        case off, starting, sharing, permission, unavailable, secure, changed, accessibility
        var engaged: Bool { self == .starting || self == .sharing }
        var problem: String? {
            switch self {
            case .permission: return "Allow Screen Recording"
            case .accessibility: return "Allow Accessibility"
            case .unavailable: return "Screen unavailable"
            case .secure: return "Secure input · screen off"
            case .changed: return "Sharing stopped"
            default: return nil
            }
        }
    }

    enum Moment: String { case earlier, command, current }

    struct Batch {
        let command: [LiveScreenFrame]
        let update: LiveScreenFrame?
    }

    /// Recognition for phrase A can finish while we're hearing phrase B.
    /// Keep A's pixels and its exact grant attached to A until delivery.
    struct Snapshot {
        let share: UUID?
        let frames: [LiveScreenFrame]
        var app: AgentMacAccess.App?
    }

    private struct Share {
        let id = UUID()
        let display: CGDirectDisplayID
        let route: Route
        let stream: LiveDisplayStreaming
        let computer: LiveMacContext?
    }

    /// Bound memory by frame count, even for a long dictation or a video.
    /// If a dialog opens and closes while speaking, keep the intermediate
    /// view when the last frame looks just like the first.
    private struct Input {
        var first: LiveScreenFrame?
        var previous: LiveScreenFrame?
        var end: [LiveScreenFrame]?

        mutating func receive(_ frame: LiveScreenFrame, after prior: LiveScreenFrame?) {
            guard end == nil else { return }
            if first == nil { first = frame }
            if let prior, frame.differs(from: prior) { previous = prior }
        }

        mutating func freeze(_ last: LiveScreenFrame?) {
            guard end == nil, let last else { return }
            let earlier = [first, previous].compactMap { $0 }.first { last.differs(from: $0) }
            end = [earlier, last].compactMap { $0 }
            first = nil
            previous = nil
        }
    }

    @Published private(set) var state: State = .off
    var destination: String? { connection?.route.provider.displayName }
    var onRevoke: ((UUID) -> Void)?
    var onClose: (() -> Void)?
    var identity: UUID? { connection?.id }
    /// The display that is shared, or the one that would be.
    var targetDisplay: CGDirectDisplayID? { connection?.display ?? display() }
    var computer: LiveMacContext? { connection?.computer }
    var commandApp: AgentMacAccess.App? { turn?.app }
    var foreground: () -> AgentMacAccess.App? = { AgentWorkspace.installed?.ports.mac?.front() }
    var route: () -> Route? = { nil }
    private let makeStream: (Bool) -> LiveDisplayStreaming
    private let permission: ScreenshotPermissionGate
    private let openSettings: () -> Void
    let canControl: () -> Bool
    let openControlSettings: () -> Void
    private let display: () -> CGDirectDisplayID?
    private let secure: () -> Bool
    private let allowed: () -> Bool
    private let timeout: Duration
    private var connection: Share?
    private var pump: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var latest: LiveScreenFrame?
    private var input: Input?
    private var turn: (id: UUID, frames: [LiveScreenFrame], app: AgentMacAccess.App?)?

    init(makeStream: @escaping @MainActor (Bool) -> LiveDisplayStreaming = { LiveDisplayStream(usingMac: $0) },
         permission: ScreenshotPermissionGate? = nil,
         openSettings: @escaping () -> Void = PermissionsHelper.openScreenRecordingSettings,
         display: @escaping @MainActor () -> CGDirectDisplayID? = { LiveDisplayStream.selectedDisplay() },
         secure: @escaping () -> Bool = { IsSecureEventInputEnabled() },
         allowed: @escaping () -> Bool = PermissionsHelper.screenRecordingGranted,
         canControl: @escaping () -> Bool = { PermissionsHelper.accessibilityGranted(prompt: false) },
         openControlSettings: @escaping () -> Void = PermissionsHelper.openAccessibilitySettings,
         timeout: Duration = .seconds(10)) {
        self.makeStream = makeStream
        self.permission = permission ?? ScreenshotPermissionGate()
        self.openSettings = openSettings
        self.canControl = canControl
        self.openControlSettings = openControlSettings
        self.display = display
        self.secure = secure
        self.allowed = allowed
        self.timeout = timeout
    }

    func toggle(usingMac: Bool = false) {
        if connection != nil { stop(); return }
        guard !secure() else { state = .secure; return }
        guard let route = route(), let display = display() else { state = .unavailable; return }
        if usingMac {
            guard route.allowsActions else { state = .changed; return }
            guard canControl() else { state = .accessibility; return }
        }
        switch permission.step() {
        case .capture: break
        case .ignoreRepeat: return
        case .requestOnly: state = .permission; return
        case .showHelp: state = .permission; openSettings(); return
        }
        let share = Share(display: display, route: route, stream: makeStream(usingMac),
                          computer: usingMac ? LiveMacContext(display: display) : nil)
        connection = share
        state = .starting
        deadline = Task { @MainActor [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard self?.connection?.id == share.id, self?.state == .starting else { return }
            self?.stop(.unavailable)
        }
        pump = Task { @MainActor [weak self] in
            var reason = State.unavailable
            do {
                let frames = try await share.stream.frames(on: share.display)
                guard !Task.isCancelled, self?.connection?.id == share.id else {
                    share.stream.stop()
                    return
                }
                for try await frame in frames {
                    guard let self, !Task.isCancelled, self.connection?.id == share.id else { return }
                    guard frame.source.display == share.display else { break }
                    if self.state == .starting {
                        self.recheck()
                        guard self.connection?.id == share.id else { return }
                        self.deadline?.cancel()
                        self.deadline = nil
                        self.state = .sharing
                    }
                    self.input?.receive(frame, after: self.latest)
                    self.latest = frame
                    if let turn = self.turn, turn.frames.isEmpty { self.turn = (turn.id, [frame], turn.app) }
                }
            } catch LiveDisplayStream.Failure.secureInput {
                reason = .secure
            } catch { }
            guard !Task.isCancelled, self?.connection?.id == share.id else { return }
            self?.stop(reason)
        }
    }

    func recheck() {
        guard let connection else { return }
        guard !secure() else { stop(.secure); return }
        guard allowed() else { stop(.permission); return }
        if connection.computer != nil, !canControl() { stop(.accessibility); return }
        guard display() == connection.display, route() == connection.route else { stop(.changed); return }
    }

    func stop(_ next: State = .off, reason: End = .screen) {
        let prior = connection
        let job = turn?.id
        if prior?.computer != nil {
            // Values come only from the two enums. Never log titles, apps or frames.
            os_log("live_computer closed reason=%{public}@ state=%{public}@ task_running=%{public}d",
                   log: Self.log, type: .default, reason.rawValue, String(describing: next), job != nil ? 1 : 0)
        }
        connection = nil
        deadline?.cancel()
        deadline = nil
        pump?.cancel()
        pump = nil
        input = nil
        latest = nil
        turn = nil
        state = next
        prior?.computer?.close()
        prior?.stream.stop()
        if prior != nil { onClose?() }
        if let job { onRevoke?(job) }
    }

    func beginInput() {
        input = connection == nil ? nil : Input(first: latest)
    }

    func finishInput() -> Snapshot {
        defer { input = nil }
        input?.freeze(latest)
        // Capture the front app with the words, before recognition or
        // model latency gives the user time to switch windows.
        return Snapshot(share: connection?.id, frames: input?.end ?? [latest].compactMap { $0 },
                        app: computer == nil ? nil : foreground())
    }

    func clearInput() { input = nil }

    func beginTurn(_ id: UUID, snapshot: Snapshot) -> Bool {
        recheck()
        guard snapshot.share == identity else { return false }
        if state.engaged {
            turn = (id, snapshot.frames.isEmpty ? [latest].compactMap { $0 } : snapshot.frames, snapshot.app)
        }
        return true
    }

    /// A follow-up changes the current moment. If the user switched pages
    /// mid-explanation, preserve the source view alongside the destination.
    func updateTurn(_ id: UUID, snapshot: Snapshot) {
        guard snapshot.share == identity, let prior = turn, prior.id == id,
              let last = snapshot.frames.last else { return }
        var frames = snapshot.frames
        if frames.count == 1, let older = prior.frames.last, last.differs(from: older) {
            frames.insert(older, at: 0)
        }
        turn = (id, frames, snapshot.app)
    }

    func finishTurn() { turn = nil }
    func currentFrame(_ id: UUID) throws -> LiveScreenFrame {
        recheck()
        guard turn?.id == id, let latest else { throw CancellationError() }
        return latest
    }

    func share(for id: UUID) -> UUID? { turn?.id == id ? connection?.id : nil }

    /// A question can arrive before the first frame. The start deadline
    /// revokes this job if ScreenCaptureKit never becomes ready.
    func waitForFirstFrame(job: UUID) async throws {
        while turn?.id == job, state == .starting {
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func batch(job: UUID, share: UUID, route: Route) throws -> Batch {
        recheck()
        guard connection?.id == share, let turn, turn.id == job,
              let original = turn.frames.last, let latest else { throw CancellationError() }
        guard connection?.route == route else { stop(.changed); throw CancellationError() }
        // A single changed checkbox can matter after an action. Only the
        // older command frame uses a threshold. SCFrameStatus.idle doesn't
        // replace latest, so a still display costs no extra input image.
        return Batch(command: turn.frames, update: latest.time > original.time ? latest : nil)
    }

    func source(job: UUID, display: CGDirectDisplayID?, moment: Moment) throws -> AgentShotSource {
        recheck()
        let frame: LiveScreenFrame?
        switch moment {
        case .command: frame = turn?.frames.last
        case .current: frame = latest
        case .earlier:
            guard let frames = turn?.frames, frames.count > 1 else {
                throw AgentWorkError.issue("no_earlier_frame", "There was no distinct earlier frame during this request.")
            }
            frame = frames.first
        }
        guard turn?.id == job, let frame, display == nil || display == frame.source.display else {
            throw AgentWorkError.issue("screen_off", "Choose Share screen in Live. Only the shared display is available.")
        }
        return frame.source
    }
}
