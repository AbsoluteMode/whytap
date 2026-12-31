import AppKit
import Combine

@MainActor
final class LumiController: ObservableObject {
    static let shared = LumiController()
    private static let preference = "sidekey.lumi.enabled"
    nonisolated static let sourceID = "builtin.lumi"

    @Published private(set) var enabled: Bool
    @Published private(set) var unreadCount = 0
    @Published private(set) var isOpen = false
    @Published private(set) var conversation = LumiConversation()
    @Published private(set) var loading = false
    @Published private(set) var thinking = false
    @Published private(set) var storageError: String?
    @Published private(set) var focusMessage: UUID?
    @Published private(set) var quote: UUID?
    @Published var draft = "" {
        didSet {
            if oldValue != draft { failedDraft = nil }
            if draft.isEmpty { draftContext = nil }
            else if oldValue.isEmpty { draftContext = conversation.messages.last?.id }
        }
    }

    var scrollAnchor: UUID?
    private var draftContext: UUID?
    private var explicitReply = false
    private var failedDraft: (text: String, context: UUID?, quote: UUID?, explicit: Bool)?
    private var panel: LumiPanel?
    var panelFrame: CGRect? { panel?.frame }
    var canSend: Bool {
        enabled && loaded && !thinking && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.utf8.count <= 16_384
    }
    private lazy var responder = LumiResponder()
    private lazy var signals = LumiSignals()
    private var responding: Task<Void, Never>?
    private var lifetime = NotifySourceLifetime()
    private var observers: Set<AnyCancellable> = []
    private var paused: Set<String> = []
    private var loaded = false
    private let writer = DispatchQueue(label: "Whytap.Lumi.history", qos: .utility)
    private let archive: LumiArchive

    private init() {
        enabled = UserDefaults.standard.bool(forKey: Self.preference)
        archive = LumiArchive(url: FileManager.default.urls(for: .applicationSupportDirectory,
            in: .userDomainMask)[0].appendingPathComponent(BuildConfig.bundleID)
            .appendingPathComponent("Lumi/conversation.json"))
    }

    // An isolated, already loaded chat with no workspace observers or
    // account defaults. The owner supplies its own storage and transport.
    init(archive: LumiArchive, conversation: LumiConversation, responder: LumiResponder) {
        enabled = true
        self.archive = archive
        self.conversation = conversation
        self.responder = responder
        loaded = true
        unreadCount = conversation.unreadCount
    }

    func start() {
        guard observers.isEmpty else { return }
        watch(NSWorkspace.shared.notificationCenter, "sleep", NSWorkspace.willSleepNotification,
              NSWorkspace.didWakeNotification)
        watch(NSWorkspace.shared.notificationCenter, "screen", NSWorkspace.screensDidSleepNotification,
              NSWorkspace.screensDidWakeNotification)
        watch(NSWorkspace.shared.notificationCenter, "session", NSWorkspace.sessionDidResignActiveNotification,
              NSWorkspace.sessionDidBecomeActiveNotification)
        watch(DistributedNotificationCenter.default(), "lock", .init("com.apple.screenIsLocked"),
              .init("com.apple.screenIsUnlocked"))
        if enabled { prepare() }
    }

    private func watch(_ center: NotificationCenter, _ reason: String,
                       _ suspend: Notification.Name, _ resume: Notification.Name) {
        center.publisher(for: suspend).receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            self.paused.insert(reason)
            if self.enabled { self.close(); self.cancelBanners() }
        }.store(in: &observers)
        center.publisher(for: resume).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.paused.remove(reason)
        }.store(in: &observers)
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        UserDefaults.standard.set(value, forKey: Self.preference)
        if value {
            prepare()
        } else {
            stop()
            unreadCount = 0
        }
    }

    private func stop() {
        close()
        responding?.cancel()
        responding = nil
        failedDraft = nil
        thinking = false
        if !observers.isEmpty { cancelBanners() }
    }

    func shutdown() {
        if enabled { stop() }
        observers.removeAll()
        writer.sync {}
    }

    private func prepare() {
        guard !loading else { return }
        if loaded { unreadCount = conversation.unreadCount; return }
        loading = true
        writer.async { [archive, weak self] in
            let result = try? archive.load()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let result {
                    self.conversation = result
                    self.loaded = true
                    self.storageError = nil
                    if self.enabled { self.unreadCount = result.unreadCount }
                    if self.isOpen {
                        self.select(self.conversation.message(self.focusMessage)?.id ?? result.firstUnread)
                    }
                } else {
                    self.storageError = "Couldn’t open the chat. Your saved messages are unchanged."
                }
                self.loading = false
            }
        }
    }

    private var canInterrupt: Bool {
        let app = AppState.shared
        // A retained task draft does not mean its editor is still visible.
        if app.todoActive {
            let tasks = TodoHoverModel.shared
            if tasks.visible && (!tasks.detached || TodoFloatingController.shared.panel?.isKeyWindow == true) {
                return false
            }
        }
        return paused.isEmpty && app.phase == .idle && app.agentPhase == .idle && !app.agentLiveActive
            && !app.meetingRecordingActive && !app.meetingSuggestionActive && !app.agentApprovalActive
            && !app.caseApprovalActive && !app.screenshotActive && !app.hotkeyRecordingActive
            && !app.calendarHoverActive && !app.calendarConnectionActive
    }

    func open(messageID: UUID? = nil) {
        guard enabled, paused.isEmpty else { return }
        if !loaded && !loading { prepare() }
        let target = conversation.message(messageID)?.id ?? conversation.firstUnread
        if isOpen {
            if let target { reveal(target) }
            panel?.makeKeyAndOrderFront(nil)
            return
        }
        cancelBanners()
        select(loaded ? target : messageID)
        let window = LumiPanel(controller: self)
        panel = window
        AppState.shared.lumiChatOpen = true
        isOpen = true
        window.present()
    }

    func close() {
        guard isOpen else { return }
        panel?.dismiss()
        panel = nil
        isOpen = false
        AppState.shared.lumiChatOpen = false
        focusMessage = nil
    }

    func readVisible(_ ids: Set<UUID>) {
        guard isOpen, panel?.isKeyWindow == true, paused.isEmpty,
              conversation.messages.contains(where: { ids.contains($0.id) && $0.unread }) else { return }
        conversation.read(ids)
        persist()
    }

    private func select(_ id: UUID?) {
        focusMessage = id
        guard loaded, !explicitReply else { return }
        if draft.isEmpty { quote = nil }
        guard let id, quote == nil else { return }
        // A banner may point into the middle of the conversation. Keep a
        // pending draft on its original topic, even across a close and reopen.
        let context = draft.isEmpty ? id : draftContext
        if !conversation.isLatestReply(context) { quote = context }
    }

    func reveal(_ id: UUID) {
        select(id)
    }

    func cancelReply() {
        failedDraft = nil
        explicitReply = false
        quote = nil
        draftContext = draft.isEmpty ? nil : conversation.messages.last?.id
    }

    func reply(to id: UUID) {
        failedDraft = nil
        explicitReply = true
        quote = id
        panel?.focusEditor()
    }

    func send() {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = quote ?? draftContext
        let signal = conversation.signal(for: target)
        let route = responder.routeID
        // Persist a local question's source before awaiting the read. A
        // cancelled read must not turn a later follow-up into a model call.
        let local = signal.flatMap { LumiSignals.query(to: text, about: $0) }
        let question = LumiMessage(.user, text, replyTo: quote, localSource: local == nil ? nil : target)
        let pending = (draft, draftContext, quote, explicitReply)
        draft = ""
        cancelReply()
        failedDraft = pending
        append(question)
        thinking = true
        responding = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.failedDraft = nil
                    self.thinking = false
                    self.responding = nil
                }
            }
            if let local {
                guard let answer = await self.signals.reply(local), !Task.isCancelled, self.enabled else { return }
                self.append(LumiMessage(.lumi, answer, replyTo: question.id))
                return
            }
            do {
                try Task.checkCancellation()
                guard route == self.responder.routeID else {
                    self.failed("The model changed. Please send your message again.", question: question.id)
                    return
                }
                let context = self.conversation.context(for: route, endingAt: target)
                let answer = try await self.responder.reply(to: text, history: context)
                guard !Task.isCancelled, self.enabled else { return }
                let historyRoute = signal == nil ? route : nil
                let rows = LumiResponder.messages(in: answer).map {
                    LumiMessage(.lumi, $0, replyTo: question.id, routeID: historyRoute)
                }
                guard !rows.isEmpty else {
                    self.failed("Lumi couldn’t get a reply. Please try again.", question: question.id)
                    return
                }
                if let historyRoute { self.conversation.confirmSend(question.id, on: historyRoute) }
                self.append(rows)
            } catch {
                guard !Task.isCancelled, self.enabled else { return }
                let reason = (error as? LocalizedError)?.errorDescription ?? "Lumi couldn’t get a reply."
                self.failed(reason, question: question.id)
            }
        }
    }

    private func failed(_ reason: String, question: UUID) {
        append(LumiMessage(.notice, reason, replyTo: question))
        // New typing, Reply and Cancel invalidate this snapshot, even if
        // the person subsequently deletes their new draft.
        guard let pending = failedDraft else { return }
        draft = pending.text
        draftContext = pending.context
        quote = pending.quote
        explicitReply = pending.explicit
    }

    private func append(_ row: LumiMessage) { append([row]) }

    /// Publish the ordered bubbles together. A close, cancellation or archive
    /// write cannot split a single answer or schedule multiple banners.
    private func append(_ rows: [LumiMessage]) {
        guard let first = rows.first else { return }
        let notify = !observers.isEmpty && !isOpen && unreadCount == 0 && first.author == .lumi && canInterrupt
        var next = conversation
        for row in rows { next.append(row) }
        // A person may already be typing as their answer arrives. Continue
        // that exchange without replacing their text or an explicit Reply.
        if first.author == .lumi, !draft.isEmpty, quote == nil, first.replyTo == draftContext {
            draftContext = rows.last?.id
        }
        conversation = next
        persist()
        if notify {
            let event = Self.notification(for: first.id)
            Task { [weak self, lifetime] in
                guard let self, !lifetime.isCancelled, self.enabled, !self.isOpen, self.canInterrupt else { return }
                await LocalNotificationHub.shared.receive(event, lifetime: lifetime)
            }
        }
    }

    // WHY: docs/decisions/2026-12-30-lumi.md
    nonisolated static func notification(for id: UUID) -> LocalNotificationEvent {
        LocalNotificationEvent(id: sourceID + ":" + id.uuidString, source: sourceID, sourceName: "Lumi",
                               title: "Lumi", body: "New message", link: nil, timestamp: Date(),
                               customTint: "#9874FF", lumiMessageID: id)
    }

    private func cancelBanners() {
        lifetime.cancel()
        lifetime = NotifySourceLifetime()
        LocalNotificationHub.shared.removePresentations(source: Self.sourceID)
    }

    private func persist() {
        let unread = conversation.unreadCount
        if unread != unreadCount { unreadCount = unread }
        writer.async { [archive, conversation, weak self] in
            let saved = (try? archive.save(conversation)) != nil
            DispatchQueue.main.async { [weak self] in
                self?.storageError = saved ? nil : "Couldn’t save this chat on your Mac."
            }
        }
    }
}
