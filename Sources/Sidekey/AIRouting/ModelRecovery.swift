import AppKit
import SwiftUI

/// A checkpoint owns just one failed operation. Only advance after a
/// successful result. The original recording stays private to the operation.
@MainActor
final class ModelRecovery: ObservableObject, Identifiable {
    typealias Operation = @MainActor (ModelRecovery) async throws -> String?
    let id = UUID()
    @Published var feature: AIFeature
    @Published var failure: ModelFailure
    @Published var original: String?
    @Published var result: String?
    @Published var reviewing = false
    @Published var details = false
    @Published var working = false
    @Published var setupOpened = false
    @Published var copied = false
    var account: ProviderAccount?
    var confirmedDestination: RecoveryDestination?
    var operation: Operation?
    var alternate: (String, () -> Void)?
    var onDiscard: (() -> Void)?
    var audio: Data?
    @Published var caption: String?
    var meetingID: UUID?
    var action = "Retry"
    var lumi = false
    var russian = false

    var title: String {
        guard russian else { return failure.description }
        switch failure.kind {
        case .key: return "Сервис отклонил ключ"
        case .rate: return "Слишком много запросов"
        case .offline: return "Нет соединения"
        case .billing: return "Проверь баланс и лимит расходов"
        case .incomplete: return "Ответ оборвался"
        default: return "Модель не ответила"
        }
    }

    init(_ feature: AIFeature, failure: ModelFailure, original: String? = nil,
         account: ProviderAccount? = nil, operation: Operation? = nil) {
        self.feature = feature
        self.failure = failure
        self.original = original
        self.account = account
        self.operation = operation
    }

    var name: String {
        if lumi { return "Lumi" }
        return switch feature {
        case .dropSmartCleanup: "Smart"
        case .dropSmart, .dropFast: "Drop"
        default: feature.title
        }
    }

    var compact: Bool {
        failure.kind == .offline && audio != nil && original == nil && !details && !working && result == nil
    }

    /// Returns true only when another surface took ownership of the result.
    func retry(now: Date = Date()) async -> Bool {
        guard let operation, !working, result == nil, failure.kind != .unconfirmed,
              (failure.retryAt ?? .distantPast) <= now else { return false }
        if failure.kind == .destination {
            caption = nil
            action = "Retry"
        }
        working = true
        defer { working = false }
        reviewing = false
        copied = false
        do {
            let output = try await operation(self)
            if let output {
                guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ModelFailure(.empty)
                }
                result = output
                audio = nil
                self.operation = nil
                return false
            }
            self.operation = nil
            return true
        } catch {
            if !(error is CancellationError) {
                failure = ModelFailure(error: error)
                failure.record(for: account)
                setupOpened = false
            }
            return false
        }
    }

    func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(text, forType: .string)
    }

    func saveAudio() {
        guard let audio else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Whytap.wav"
        panel.allowedContentTypes = [.wav]
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try ProviderBatchTranscriber.wavFile(audio).write(to: url, options: .atomic) }
            catch { self?.caption = "Couldn’t save the file. The recording is still here." }
        }
    }
}

/// Accept the very first click without making the user's editor resign.
final class RecoveryHostingView: NSHostingView<RecoveryStack> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class RecoveryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Pending requests live only in memory. Closing a card or starting another
/// take never clears a pending request. No automatic model calls on reopen.
@MainActor
final class ModelRecoveryCenter: ObservableObject {
    static let shared = ModelRecoveryCenter()
    @Published private(set) var items: [ModelRecovery] = []
    @Published var collapsed = false
    var settings: ((AIFeature) -> Void)?
    private var panel: NSPanel?
    private var host: NSHostingView<RecoveryStack>?
    private var paused = false
    @Published private(set) var selectedIndex = 0
    var visible: ModelRecovery? { items.indices.contains(selectedIndex) ? items[selectedIndex] : nil }

    func resolveMeeting(_ id: UUID) {
        for item in items where item.meetingID == id { remove(item) }
    }

    func checkSentMail() {
        let item = ModelRecovery(.agent, failure: ModelFailure(.unconfirmed))
        item.caption = "The email may have been sent. Check Sent in the connected Gmail account before sending again."
        item.alternate = ("Open Sent", { [weak self, weak item] in
            guard let url = URL(string: "https://mail.google.com/mail/#sent"), NSWorkspace.shared.open(url),
                  let item else { return }
            self?.remove(item)
        })
        offer(item)
    }

    func offer(_ item: ModelRecovery) {
        guard !items.contains(where: { $0 === item }) else { return }
        selectedIndex = 0
        items.insert(item, at: 0)
        collapsed = false
        display()
    }

    func remove(_ item: ModelRecovery, discard: Bool = false) {
        guard let index = items.firstIndex(where: { $0 === item }), !discard || !item.working else { return }
        if selectedIndex > index { selectedIndex -= 1 }
        else if selectedIndex == items.count - 1 && index == selectedIndex { selectedIndex = 0 }
        items.remove(at: index)
        item.operation = nil
        if discard { item.onDiscard?() }
        item.onDiscard = nil
        if items.isEmpty { panel?.orderOut(nil) }
        else { display() }
    }

    func pause(_ value: Bool) {
        paused = value
        if value { collapsed = true; panel?.orderOut(nil) }
        else { display() }
    }

    func next() {
        guard items.count > 1 else { return }
        selectedIndex = (selectedIndex + 1) % items.count
    }

    private func display() {
        guard !paused, !items.isEmpty, settings != nil else { return }
        if panel == nil {
            let panel = RecoveryPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.becomesKeyOnlyIfNeeded = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.sharingType = .none
            let root = RecoveryHostingView(rootView: RecoveryStack(center: self))
            root.sizingOptions = [.intrinsicContentSize]
            panel.contentView = root
            panel.isReleasedWhenClosed = false
            self.panel = panel
            host = root
        }
        resize()
        panel?.orderFrontRegardless()
    }

    func resize() {
        guard let panel, let host else { return }
        let area = IslandScreenResolver.currentVisibleFrame()
        let edge = IslandScreenResolver.currentDescriptor().edge
        let ring = edge.inputLayout(in: area).ring
        let size = host.intrinsicContentSize
        guard size.width > 0, size.height > 0 else { return }
        var frame = CGRect(origin: CGPoint(x: ring.midX - size.width / 2, y: ring.midY - size.height / 2), size: size)
        if edge.side.horizontal {
            frame.origin.y = edge.side == .bottom ? area.minY + 18 : area.maxY - size.height - 18
        } else {
            frame.origin.x = edge.side == .left ? area.minX + 18 : area.maxX - size.width - 18
        }
        frame.origin.y = max(area.minY, min(area.maxY - size.height, frame.minY))
        frame.origin.x = max(area.minX, min(area.maxX - size.width, frame.minX))
        if panel.frame != frame.integral { panel.setFrame(frame.integral, display: true) }
    }
}

struct RecoveryStack: View {
    @ObservedObject var center: ModelRecoveryCenter
    var body: some View {
        Group {
            if let item = center.visible {
                RecoveryCard(center: center, item: item).id(item.id)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
            Task { @MainActor in center.resize() }
        }
    }
}

struct RecoveryButton: View {
    let text: String
    var icon: String?
    var primary = false
    var disabled = false
    let action: () -> Void
    @State private var hover = false
    @FocusState private var focused
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon) }
                if !text.isEmpty { Text(text) }
            }.font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, text.isEmpty ? 6 : 10).frame(minHeight: text.isEmpty ? 22 : 26)
                .foregroundStyle(primary ? Color.black : .white)
                .background(primary ? Color.white.opacity(hover && !disabled ? 0.8 : 1) :
                                Color.white.opacity(hover && !disabled ? 0.24 : (text.isEmpty ? 0 : 0.12)), in: Capsule())
                .overlay(Capsule().stroke(focused ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(Capsule())
        }
        .buttonStyle(RecoveryPress()).focused($focused).disabled(disabled).opacity(disabled ? 0.5 : 1)
        .onHover { hover = $0 }
    }

    private struct RecoveryPress: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

private struct RecoveryCard: View {
    @ObservedObject var center: ModelRecoveryCenter
    @ObservedObject var item: ModelRecovery

    var close: some View {
        RecoveryButton(text: "", icon: "xmark") { center.collapsed = true }.accessibilityLabel("Minimize")
    }

    var body: some View {
        Group {
            if center.collapsed {
                RecoveryButton(text: "\(item.name) · \(center.items.count) pending", icon: "chevron.right") {
                    center.collapsed = false
                }.padding(4)
            } else if item.compact {
                HStack(spacing: 7) {
                    close
                    RecoveryButton(text: "No connection · Audio kept") { item.details = true }
                        .help("Show details and save recording")
                    retry
                }.padding(.horizontal, 7).padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 5) {
                        close
                        if let account = item.account {
                            Text(account.kind.displayName).lineLimit(1)
                            Text("·")
                        }
                        Text(item.name).fontWeight(.medium)
                        Spacer()
                        if center.items.count > 1 {
                            RecoveryButton(text: "\(center.selectedIndex + 1)/\(center.items.count)", icon: "chevron.right") { center.next() }
                                .accessibilityLabel("Next pending request")
                        }
                        RecoveryButton(text: "", icon: "info.circle") { item.details.toggle() }.accessibilityLabel("Details")
                    }.foregroundStyle(.secondary)
                    if let output = item.result {
                        preview("Recovered text", output)
                        HStack {
                            RecoveryButton(text: "Done") { center.remove(item) }
                            Spacer()
                            copy(output, "Copy text")
                        }
                    } else if item.working {
                        HStack { ProgressView().controlSize(.small); Text(item.russian ? "Повторяю…" : "Retrying \(item.name)…") }
                    } else {
                        if item.reviewing, let original = item.original, let partial = item.failure.preview {
                            preview("Full transcript", original)
                            preview("Incomplete result", partial)
                        } else {
                            if item.lumi, let question = item.original {
                                preview(item.russian ? "Черновик" : "Draft", question)
                            }
                            Text(item.title).font(.system(size: 16, weight: .semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            Text(item.caption ?? (item.original != nil ? "Nothing was pasted. Your original text is still here." :
                                item.audio != nil ? "Your recording is kept on this Mac until you quit Whytap." : ""))
                                .foregroundStyle(.secondary).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            if [.local, .loading].contains(item.failure.kind) {
                                RecoveryButton(text: "Model settings") { center.settings?(item.feature) }
                            } else if let original = item.original { copy(original, item.russian ? "Скопировать" :
                                (item.failure.kind == .insertion ? "Copy text" : "Copy original")) }
                            else if let alternate = item.alternate {
                                RecoveryButton(text: alternate.0) { alternate.1() }
                            } else if item.audio != nil {
                                RecoveryButton(text: "Save audio…", icon: "square.and.arrow.down") { item.saveAudio() }
                            }
                            Spacer()
                            if item.original != nil && item.failure.preview != nil && !item.reviewing {
                                RecoveryButton(text: "Review", icon: "chevron.right", primary: true) { item.reviewing = true }
                            } else if let title = item.failure.setupAction, !item.setupOpened,
                                      ![.local, .loading].contains(item.failure.kind) {
                                RecoveryButton(text: item.russian ? (item.failure.kind == .billing ? "Баланс" : "Настройки") : title, primary: true) {
                                    item.setupOpened = true
                                    if item.failure.kind == .billing, let kind = item.account?.kind,
                                       let url = OnboardingKeyProvider.of(kind)?.billingURL {
                                        NSWorkspace.shared.open(url)
                                    } else { center.settings?(item.feature) }
                                }
                            } else if item.operation != nil { retry }
                        }
                    }
                    if item.details && !item.working && item.result == nil {
                        Divider()
                        HStack {
                            if item.audio != nil {
                                RecoveryButton(text: "Save audio…") { item.saveAudio() }
                            } else if let alternate = item.alternate {
                                RecoveryButton(text: alternate.0) { alternate.1() }
                            } else { Text(item.failure.status.map { "HTTP \($0)" } ?? item.name).foregroundStyle(.secondary) }
                            Spacer()
                            RecoveryButton(text: item.russian ? "Отменить" : "Discard", icon: "trash") { center.remove(item, discard: true) }
                        }
                    }
                }.padding(14).frame(width: item.reviewing ? 355 : 320)
            }
        }.font(.system(size: 13)).foregroundStyle(.white)
            .background(Color(white: 0.065), in: RoundedRectangle(cornerRadius: 18))
            .environment(\.colorScheme, .dark)
    }

    private func preview(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(.secondary).font(.caption)
            ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(height: 84)
        }.padding(9).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func copy(_ text: String, _ label: String) -> some View {
        RecoveryButton(text: item.copied ? (item.russian ? "Скопировано" : "Copied") : label, icon: item.copied ? "checkmark" : "doc.on.doc") {
            item.copy(text)
        }
    }

    private var retry: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let delay = max(0, Int(ceil((item.failure.retryAt ?? .distantPast).timeIntervalSince(context.date))))
            RecoveryButton(text: delay > 0 ? (item.russian ? "Через \(delay) с" : "Retry in \(delay)s") : item.action, icon: "arrow.clockwise",
                           primary: !item.compact, disabled: delay > 0 || item.working) {
                Task { @MainActor in if await item.retry() { center.remove(item) } }
            }
        }
    }
}
