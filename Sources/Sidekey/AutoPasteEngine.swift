import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os.log

/// Snapshot of the user's system pasteboard captured before the drop
/// pipeline mutates it. Each item is a dictionary keyed by raw
/// `NSPasteboard.PasteboardType` string (`"public.utf8-plain-text"`, etc.)
/// with the corresponding `Data` payload. Empty `items` means the
/// pasteboard had no readable items at snapshot time (the restore step
/// will then just clear the pasteboard).
struct PasteboardSnapshot: Equatable {
    let items: [[String: Data]]
}

/// Orchestrates the drop-pipeline paste step. The drop hotkey may still be
/// physically held when the model returns, the floating panel may have
/// shifted focus, and posting CGEvents requires the Post Event TCC
/// permission. This engine sequences:
///
/// ```
/// hotkey press  -> rememberTargetBeforeRecording()  (capture pid + name)
/// model returns -> paste(text):
///   1. snapshot the current pasteboard so we can restore it after the
///      synth paste settles — drop must NOT pollute the user's clipboard
///      history (dictation lives in the drop history surface instead)
///   2. set the shared clipboard-suppression flag so `ClipboardWatcher`
///      does not record either the dictation OR the restored snapshot as
///      a clipboard history entry
///   3. write the dictation text to the pasteboard
///   4. preflight Post Event permission (advisory log only)
///   5. wait until Cmd/Opt/Ctrl/Shift modifiers are all released
///   6. restore frontmost focus to the remembered target (if it's still
///      alive)
///   7. allow 80 ms for focus changes, then always give the pasteboard
///      80 ms without blocking the main thread
///   8. post Cmd+V via explicit Command-down / V-down / V-up / Command-up
///      sequence with 12 ms between events
///   9. return; restore the pasteboard snapshot asynchronously once the
///      target has read the dictation (or after a fallback timeout), unless
///      the clipboard was replaced in the meantime
/// ```
///
/// Step 7 allows a shorter publication wait for realtime Drop when plain
/// text is already advertised and no activation is needed.
///
/// The dictation is published as promised data (`PromisedPasteboardPayload`)
/// so the engine learns when a reader takes it: Chromium/Electron targets
/// read only when the page handles the paste, which can be long after a
/// fixed delay. A take that arrives before the restore inherits the
/// pending snapshot instead of snapshotting the previous dictation.
/// WHY: .project-docs/decisions/2026-11-27-drop-paste-restore-on-read.md
///
/// Failure modes:
///  * Empty text -> return false BEFORE snapshotting (nothing happened).
///  * Pasteboard write fails -> return false; no restore (write never
///    landed). Suppression flag is cleared.
///  * Modifier-wait timeout -> return false; restore the snapshot so the
///    user's clipboard is not left holding the dictation. Suppression
///    flag is cleared.
///
/// A take that began in one of Whytap's own text editors skips all of the
/// above: `paste(_:)` inserts the text into that editor's selection, without
/// the clipboard or a key event (`rememberDropTarget()`).
///
/// All collaborators are injectable for unit tests via the designated
/// initialiser. The convenience init binds the production defaults.
@MainActor
final class AutoPasteEngine {
    struct RememberedTarget: Equatable {
        let pid: pid_t
        let name: String
        var returnedField: ReturnedField?
    }

    /// A Drop returning from Tasks and a History selection can bind
    /// delivery to the original external window and field.
    /// Keep the check on the take, independent of later foreground captures.
    final class ReturnedField: Equatable {
        let focused: @MainActor () -> Bool

        init(_ focused: @escaping @MainActor () -> Bool) { self.focused = focused }
        static func == (lhs: ReturnedField, rhs: ReturnedField) -> Bool { lhs === rhs }
    }

    /// Selection can become visible to Accessibility after the setter returns.
    /// Never wait for that update with a synthetic modifier held down.
    struct EditSelection {
        let prepare: @MainActor () async -> Bool
        let isCurrent: @MainActor () -> Bool
        /// After the first Unicode event the original selection no longer
        /// exists. Verify the inserted prefix against the same editor instead.
        var acceptsPrefix: (@MainActor (String) async -> Bool)? = nil
        var insertDirect: (@MainActor (String) -> Bool)? = nil
        /// Once a write might have reached the editor, never replay the edit.
        var willPost: (@MainActor () -> Void)? = nil
        var allowsChunkedInsertion = false
        /// Before selecting anything, a verified draft may narrow the
        /// replacement to a single event and its exact original subrange.
        var singleEventCorrection: (@MainActor () -> String?)? = nil
    }

    typealias FlagsStateFn = () -> CGEventFlags
    typealias FrontmostAppInfoFn = () -> RememberedTarget?
    typealias ActivateFn = (pid_t) -> Bool
    typealias IsTerminatedFn = (pid_t) -> Bool
    typealias PermissionFn = (Bool) -> Bool
    typealias PasteboardWriteFn = (String) -> (before: Int, after: Int)?
    typealias RichPasteboardWriteFn = (SmartRichTextPaste) -> (before: Int, after: Int)?
    typealias PostEventFn = (CGKeyCode, Bool, CGEventFlags) -> Void
    /// Posts one key event to one process only (`CGEvent.postToPid`).
    typealias PostEventToPidFn = (CGKeyCode, Bool, CGEventFlags, pid_t) -> Void
    typealias SleepUsFn = (UInt32) -> Void
    /// Sleeps without blocking the main thread, so AppKit can deliver
    /// pasteboard read requests (promised data) meanwhile.
    typealias AsyncSleepMsFn = (UInt64) async -> Void
    typealias NowMsFn = () -> UInt64
    /// Only Drop can route around a remote copy. A local empty board
    /// still has a non-nil snapshot with zero items.
    typealias PasteboardSnapshotFn = () -> PasteboardSnapshot?
    typealias DirectInsertFn = (String, pid_t) -> Bool
    typealias PasteboardRestoreFn = (PasteboardSnapshot) -> Void
    typealias SetClipboardSuppressionFn = (Bool) -> Void
    typealias SuppressClipboardThroughFn = (Int) -> Void
    typealias CurrentChangeCountFn = () -> Int

    /// A text editor of this app that had keyboard focus when a Drop take
    /// began. `insert` puts the text into its selection and returns false
    /// once that editor is gone.
    struct LocalEditorTarget {
        let name: String
        let insert: (String) -> Bool
    }
    typealias LocalEditorFn = () -> LocalEditorTarget?

    /// Logger seam. The string passed in is already formatted with the
    /// diagnostic-line key/value pairs (`autopaste_foo k=v`); the production
    /// default forwards it to `os_log` as a public message; tests can
    /// capture into an array.
    enum LogLevel { case info, error }
    typealias LogFn = (LogLevel, String) -> Void

    // MARK: - Public configuration

    /// Time budget for waiting until physical modifiers are released. 800 ms
    /// matches friend's recipe; longer than this and we'd rather drop into
    /// the fallback toast than block the pipeline indefinitely.
    static let modifierWaitBudgetMs: UInt64 = 800
    static let modifierPollIntervalMs: UInt64 = 20

    /// Time budget for the frontmost app to match the activated target.
    static let focusRestoreBudgetMs: UInt64 = 500
    static let focusRestorePollIntervalMs: UInt64 = 25

    /// Separate allowances for app activation and pasteboard publication.
    /// Drop can skip the former when the target already has focus.
    static let postFocusSettleMs: UInt32 = 80
    static let postWriteSettleMs: UInt32 = 80

    /// Microsecond gap between adjacent synthesised key events. Friend's
    /// section 7: shorter than this and some apps coalesce / drop events.
    static let keyEventGapUs: UInt32 = 12_000

    /// Keep a main-loop interval for other readers even after publication.
    static let publishedTextSettleMs: UInt32 = 40

    /// Why the last `paste(_:)` stopped without pasting, when the take can
    /// be retried as is (its text kept): the take's target was not in
    /// front, the clipboard changed, or a remote copy prevented a paste.
    /// nil after a paste, or after a refusal that is not retryable (quit,
    /// held modifiers, a failed write).
    enum PasteRefusal: Equatable {
        case targetNotInFront
        case whytapHasFocus
        case fieldChanged
        case noInputField
        case clipboardChanged
        case remoteClipboard
    }

    /// The result of one `paste` operation: whether it pasted, why it was
    /// refused (if retryable) and the target it was bound to. Callers that
    /// keep a refused take use the outcome of their own operation
    /// (`pasteWithOutcome`), never fields another queued take may change.
    struct PasteOutcome: Equatable {
        let pasted: Bool
        let refusal: PasteRefusal?
        /// The target this operation was bound to; a refused take keeps it,
        /// so its Retry goes to the same app even if another capture (a new
        /// History open) changed the remembered target meanwhile.
        let target: RememberedTarget?
        /// A prefix went to the original process. The focused conversation
        /// within that process cannot be identified safely for a retry.
        var partialUnicode = false
    }
    /// The outcome of the most recently finished `paste`, of any kind
    /// (including a Whytap editor insert and an empty text).
    private(set) var lastOutcome: PasteOutcome?
    var lastPasteRefusal: PasteRefusal? { lastOutcome?.refusal }
    var lastPasteTarget: RememberedTarget? { lastOutcome?.target }
    /// The refusal of the operation holding the paste turn.
    private var operationRefusal: PasteRefusal?
    private var operationPostedUnicode = false

    /// When the user's clipboard comes back after a Drop paste.
    struct RestoreTiming: Equatable {
        /// How often the pending restore checks for reads and replacements.
        var pollMs: UInt64 = 10
        /// Quiet time after the last read of the dictation before the
        /// restore: readers that take several types read them in a burst.
        var afterReadMs: UInt64 = 150
        /// Restore anyway when no reader took the dictation after Cmd+V
        /// (the target ignored the paste, or a reader took it before Cmd+V
        /// and the target was served from the pasteboard's cache).
        var fallbackMs: UInt64 = 2_000

        static let standard = RestoreTiming()
    }

    private static let vKeyCode: CGKeyCode = 0x09     // kVK_ANSI_V
    private static let commandKeyCode: CGKeyCode = 0x37 // kVK_Command

    // MARK: - Injected collaborators

    private let flagsState: FlagsStateFn

    /// A held modifier or Shot can temporarily own input. Leave the answer
    /// with the live phrase until it can recheck the original field.
    var canPostLiveEdit: Bool {
        !AppState.shared.screenshotActive &&
            flagsState().intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
    }

    /// Terminal translates the physical arrow key independently of the
    /// synthetic Shift flag. Send only complete Shift-Left key sequences
    /// to the checked chat, while the pending paste is still ours.
    // WHY: docs/decisions/2026-12-26-drop-edit-terminal.md
    func extendChatSelection(by count: Int, in target: RememberedTarget) -> Bool {
        let left = "\u{1b}[1;2D"
        guard count > 0, count <= DropUnicodeInput.eventLimit / left.utf16.count,
              !Task.isCancelled, let claim, currentChangeCount() == claim.ownedChangeCount,
              target.pid > 0, !isTerminated(target.pid), targetBundleID(target.pid) == "com.apple.Terminal",
              permissionGranted(false), canPostLiveEdit, frontmostAppInfo()?.pid == target.pid else { return false }
        return postUnicode(String(repeating: left, count: count), target.pid)
    }

    private let frontmostAppInfo: FrontmostAppInfoFn
    private let activate: ActivateFn
    private let isTerminated: IsTerminatedFn
    private let permissionGranted: PermissionFn
    private let pasteboardWrite: PasteboardWriteFn
    private let richPasteboardWrite: RichPasteboardWriteFn?
    private let postEvent: PostEventFn
    private let postEventToPid: PostEventToPidFn
    private let sleepUs: SleepUsFn
    private let asyncSleepMs: AsyncSleepMsFn
    private let nowMs: NowMsFn
    private let logEmit: LogFn
    private let pasteboardSnapshot: PasteboardSnapshotFn
    private let directInsert: DirectInsertFn
    private let targetBundleID: (pid_t) -> String?
    private let browserFieldFocus: (pid_t) -> (() -> Bool)?
    private let postUnicode: DirectInsertFn
    private let pasteboardRestore: PasteboardRestoreFn
    private let setClipboardSuppression: SetClipboardSuppressionFn
    private let suppressClipboardThrough: SuppressClipboardThroughFn
    private let currentChangeCount: CurrentChangeCountFn
    private let canShortenTextWait: (Int) -> Bool
    private let localEditor: LocalEditorFn
    private let readMonitor: PasteboardReadMonitor
    private let restoreTiming: RestoreTiming
    private let writeLedger: PasteboardWriteLedger

    // MARK: - State

    /// The clipboard generation a Drop paste wrote and still owns, with the
    /// user's clipboard to give back. It exists from the dictation write
    /// until the restore, a handoff to the next take, or a replacement.
    private final class ClipboardClaim {
        let snapshot: PasteboardSnapshot
        /// The plain text written, to recognise the dictation after another
        /// Whytap feature snapshotted it and wrote it back (a round trip).
        let plainText: String
        /// The change count of Drop's own write, or of a round trip that
        /// put the dictation back. Any other content is not Drop's.
        var ownedChangeCount: Int
        /// The last change count found to hold foreign content.
        var foreignChangeCount: Int?
        var restoredChangeCount: Int?
        /// The restore after Cmd+V; nil before Cmd+V.
        var task: Task<Void, Never>?
        /// A newer take waits to write: end at the restore point without
        /// restoring and hand the snapshot over.
        var successorWaiting = false
        private(set) var handedOver = false

        init(snapshot: PasteboardSnapshot, plainText: String, ownedChangeCount: Int) {
            self.snapshot = snapshot
            self.plainText = plainText
            self.ownedChangeCount = ownedChangeCount
        }

        func handOver() { handedOver = true }
    }
    private var claim: ClipboardClaim?
    /// Bumped by `flushPendingRestore` (quit): every Drop paste that began
    /// before it stops before its clipboard write or key events.
    private var flushGeneration = 0
    /// Drop and History serialize writes through delivery and handoff.
    private var pasteTurnBusy = false
    private var pasteTurnWaiters: [CheckedContinuation<Void, Never>] = []

    private var remembered: RememberedTarget?
    // History captures its own foreground app, even while a take awaits Retry.
    // WHY: docs/decisions/2026-12-24-settings-return-focus.md
    private(set) var dropRecipient: RememberedTarget?
    private var beganWithoutField = false
    private let canReceiveDropKeys: (pid_t) -> Bool
    private let focusedEditorApp: FrontmostAppInfoFn
    private let returnTasksFocus: (pid_t) -> ReturnedField?
    /// The current Drop take's own-app editor, if it began in one. Only
    /// `rememberDropTarget()` changes it: opening History re-captures the
    /// frontmost app, and a Retry afterwards must still not paste elsewhere.
    private var dropEditor: LocalEditorTarget?
    var hasLocalDropTarget: Bool { dropEditor != nil }

    // MARK: - Initialisers

    convenience init(suppression: ClipboardSuppression = .shared,
                     isRealtimeDrop: @escaping @MainActor () -> Bool = { false }) {
        let log = OSLog(subsystem: "com.rootwise.sidekey", category: "pipeline")
        let reads = PasteboardReadMonitor()
        let ledger = PasteboardWriteLedger()
        self.init(
            flagsState: { CGEventSource.flagsState(.hidSystemState) },
            frontmostAppInfo: AutoPasteEngine.defaultFrontmostAppInfo,
            activate: AutoPasteEngine.defaultActivate,
            isTerminated: AutoPasteEngine.defaultIsTerminated,
            permissionGranted: PermissionsHelper.postEventAccessGranted,
            pasteboardWrite: { AutoPasteEngine.writePromisedText($0, to: .general, reads: reads, ledger: ledger) },
            richPasteboardWrite: { AutoPasteEngine.writeRichContent($0, to: .general, reads: reads, ledger: ledger) },
            postEvent: AutoPasteEngine.defaultPostEvent,
            postEventToPid: AutoPasteEngine.defaultPostEventToPid,
            sleepUs: { usleep($0) },
            asyncSleepMs: { try? await Task.sleep(nanoseconds: $0 * 1_000_000) },
            nowMs: { DispatchTime.now().uptimeNanoseconds / 1_000_000 },
            logEmit: { level, message in
                let type: OSLogType = (level == .error) ? .error : .info
                os_log("%{public}@", log: log, type: type, message)
            },
            pasteboardSnapshot: { Pasteboard.snapshot(of: .general) },
            directInsert: TextInserter.insertInFocusedField,
            targetBundleID: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
            browserFieldFocus: { DropEditTarget.Field.focusedField(pid: $0)?.focused },
            postUnicode: DropUnicodeInput.post,
            pasteboardRestore: Pasteboard.restore,
            setClipboardSuppression: { flag in suppression.setSuppressed(flag) },
            suppressClipboardThrough: { count in suppression.suppressThrough(changeCount: count) },
            currentChangeCount: { NSPasteboard.general.changeCount },
            canShortenTextWait: { generation in
                isRealtimeDrop() && PromisedPasteboardPayload.publishesText(on: .general, generation: generation)
            },
            localEditor: {
                guard let editor = DropLocalEditor(focusedIn: DropLocalEditor.keyWindow) else { return nil }
                let name = NSRunningApplication.current.localizedName ?? "Whytap"
                return LocalEditorTarget(name: name, insert: { editor.insert($0) })
            },
            canReceiveDropKeys: { pid in
                // A nonactivating panel can own the keyboard even though
                // NSWorkspace still reports the external app in front.
                let keyWindow = DropLocalEditor.keyWindow
                if pid != getpid() { return keyWindow == nil }
                // Native editors are handled directly. Keep the responder
                // chain for web editors such as Meeting Notes.
                return keyWindow?.isVisible == true && NSApp.target(forAction: #selector(NSText.paste(_:))) != nil
            },
            focusedEditorApp: Self.systemFocusedEditorApp,
            returnTasksFocus: Self.returnPassiveTasksFocus,
            readMonitor: reads,
            writeLedger: ledger
        )
    }

    init(
        flagsState: @escaping FlagsStateFn,
        frontmostAppInfo: @escaping FrontmostAppInfoFn,
        activate: @escaping ActivateFn,
        isTerminated: @escaping IsTerminatedFn,
        permissionGranted: @escaping PermissionFn,
        pasteboardWrite: @escaping PasteboardWriteFn,
        richPasteboardWrite: RichPasteboardWriteFn? = nil,
        postEvent: @escaping PostEventFn,
        postEventToPid: @escaping PostEventToPidFn = { _, _, _, _ in },
        sleepUs: @escaping SleepUsFn,
        asyncSleepMs: @escaping AsyncSleepMsFn = { _ in await Task.yield() },
        nowMs: @escaping NowMsFn,
        logEmit: @escaping LogFn,
        pasteboardSnapshot: @escaping PasteboardSnapshotFn = { PasteboardSnapshot(items: []) },
        directInsert: @escaping DirectInsertFn = { _, _ in false },
        targetBundleID: @escaping (pid_t) -> String? = { _ in nil },
        browserFieldFocus: @escaping (pid_t) -> (() -> Bool)? = { _ in nil },
        postUnicode: @escaping DirectInsertFn = { _, _ in false },
        pasteboardRestore: @escaping PasteboardRestoreFn = { _ in },
        setClipboardSuppression: @escaping SetClipboardSuppressionFn = { _ in },
        suppressClipboardThrough: @escaping SuppressClipboardThroughFn = { _ in },
        currentChangeCount: @escaping CurrentChangeCountFn = { 0 },
        canShortenTextWait: @escaping (Int) -> Bool = { _ in false },
        localEditor: @escaping LocalEditorFn = { nil },
        canReceiveDropKeys: @escaping (pid_t) -> Bool = { _ in true },
        focusedEditorApp: @escaping FrontmostAppInfoFn = { nil },
        returnTasksFocus: @escaping (pid_t) -> ReturnedField? = { _ in nil },
        readMonitor: PasteboardReadMonitor = PasteboardReadMonitor(),
        restoreTiming: RestoreTiming = .standard,
        writeLedger: PasteboardWriteLedger = PasteboardWriteLedger()
    ) {
        self.flagsState = flagsState
        self.frontmostAppInfo = frontmostAppInfo
        self.activate = activate
        self.isTerminated = isTerminated
        self.permissionGranted = permissionGranted
        self.pasteboardWrite = pasteboardWrite
        self.richPasteboardWrite = richPasteboardWrite
        self.postEvent = postEvent
        self.postEventToPid = postEventToPid
        self.sleepUs = sleepUs
        self.asyncSleepMs = asyncSleepMs
        self.nowMs = nowMs
        self.logEmit = logEmit
        self.pasteboardSnapshot = pasteboardSnapshot
        self.directInsert = directInsert
        self.targetBundleID = targetBundleID
        self.browserFieldFocus = browserFieldFocus
        self.postUnicode = postUnicode
        self.pasteboardRestore = pasteboardRestore
        self.setClipboardSuppression = setClipboardSuppression
        self.suppressClipboardThrough = suppressClipboardThrough
        self.currentChangeCount = currentChangeCount
        self.canShortenTextWait = canShortenTextWait
        self.localEditor = localEditor
        self.canReceiveDropKeys = canReceiveDropKeys
        self.focusedEditorApp = focusedEditorApp
        self.returnTasksFocus = returnTasksFocus
        self.readMonitor = readMonitor
        self.restoreTiming = restoreTiming
        self.writeLedger = writeLedger
    }

    // MARK: - Public API

    /// Capture the frontmost app at hotkey-press time, before any UI shifts
    /// focus. The drop pipeline reuses this snapshot in `paste(_:)` to
    /// restore focus if it has drifted by the time the model returns.
    func rememberTargetBeforeRecording() {
        guard let target = frontmostAppInfo() else {
            remembered = nil
            logEmit(.info, "autopaste_target_remembered name=(none) pid=0")
            return
        }
        remembered = target
        logEmit(.info, "autopaste_target_remembered name=\(target.name) pid=\(target.pid)")
    }

    /// Start of a Drop take. Besides the frontmost app this remembers a text
    /// editor of Whytap itself that has the keyboard (the floating Translate
    /// input is key while another app stays frontmost). Such a take is
    /// delivered into that editor and nowhere else.
    /// WHY: .project-docs/decisions/2026-11-18-drop-into-whytap-editors.md
    func rememberDropTarget(returningTo target: @autoclosure () -> RememberedTarget? = nil) {
        dropEditor = localEditor()
        rememberTargetBeforeRecording()
        dropRecipient = remembered
        beganWithoutField = false
        if dropEditor != nil {
            logEmit(.info, "autopaste_target_local_editor")
        } else if let pid = remembered?.pid, pid != getpid(), let field = returnTasksFocus(pid) {
            dropRecipient?.returnedField = field
            logEmit(.info, "autopaste_target_tasks_return")
        } else if remembered?.pid == getpid(), !canReceiveDropKeys(getpid()) {
            if let focused = focusedEditorApp(), focused.pid != getpid(), !isTerminated(focused.pid) {
                dropRecipient = focused
                logEmit(.info, "autopaste_target_focused_editor")
            } else if let target = target(), target.pid != getpid(), !isTerminated(target.pid) {
                dropRecipient = target
                logEmit(.info, "autopaste_target_settings_return")
            } else {
                beganWithoutField = true
            }
        }
    }

    /// An explicit retry after an empty Whytap window needs a fresh
    /// recipient. Never consult History's last selection.
    func retryRecipient() -> RememberedTarget? {
        guard let app = frontmostAppInfo(), app.pid != getpid(), canReceiveDropKeys(app.pid) else { return nil }
        return app
    }

    /// What the take's processing may know about its destination. An editor
    /// of this app has no pid: the frontmost app is not where the text goes,
    /// so Smart reads no Accessibility context from it and keeps plain text.
    func currentDropTarget() -> (name: String?, pid: pid_t?) {
        if let dropEditor { return (dropEditor.name, nil) }
        return (dropRecipient?.name, beganWithoutField ? nil : dropRecipient?.pid)
    }

    /// Returns the last value captured by `rememberTargetBeforeRecording()`.
    /// Internal because the production AppDelegate already has the name in
    /// hand from its own capture path; exposing this keeps the engine
    /// authoritative when callers want one consistent source.
    func currentTarget() -> RememberedTarget? {
        remembered
    }

    /// Convenience accessor for the remembered target's display name.
    /// Used by the history strip's "Paste to <App> ↵" hint as a fallback
    /// when `NSWorkspace.frontmostApplication` returns Sidekey itself.
    var currentTargetName: String? { remembered?.name }

    /// Full paste pipeline. Returns `true` once Cmd+V was posted.
    ///
    /// Pasteboard semantics: the engine snapshots the user's current
    /// pasteboard contents before any mutation and restores them after
    /// the target has read the dictation (`RestoreTiming`). The restore
    /// runs after this method returns. Drop dictation never lingers in the
    /// clipboard — the user re-pastes from the drop history surface if
    /// they want the dictation back. Drop owns only the clipboard
    /// generation it wrote: it never restores over, or pastes, newer
    /// content. If that content arrives before Cmd+V the paste stops and
    /// returns `false`. Other failures before Cmd+V give the clipboard
    /// back at once.
    func paste(_ text: String, formatting: SmartFormattingProfile = .plain) async -> Bool {
        await paste(text, formatting: formatting, to: dropRecipient ?? remembered)
    }

    /// `paste(_:formatting:)` bound to an explicit target instead of the
    /// currently remembered one. Retry of a refused take uses the target
    /// that take was bound to (`lastPasteTarget`).
    func paste(_ text: String, formatting: SmartFormattingProfile = .plain, to boundTarget: RememberedTarget?) async -> Bool {
        await pasteWithOutcome(text, formatting: formatting, to: boundTarget).pasted
    }

    /// `paste` with the full outcome of this one operation.
    func pasteWithOutcome(
        _ text: String,
        formatting: SmartFormattingProfile = .plain,
        to boundTarget: RememberedTarget?,
        editSelection: EditSelection? = nil,
        beforePaste: ((RememberedTarget) -> Void)? = nil
    ) async -> PasteOutcome {
        guard !text.isEmpty else {
            return finish(PasteOutcome(pasted: false, refusal: nil, target: nil))
        }

        // A take that began in one of Whytap's own editors goes straight
        // into it. Cmd+V would be handled on this thread only after the
        // clipboard restore below, pasting the user's previous clipboard;
        // and once that editor is gone the keys would reach another app.
        // WHY: .project-docs/decisions/2026-11-18-drop-into-whytap-editors.md
        if let dropEditor, editSelection == nil {
            let inserted = dropEditor.insert(text)
            if inserted {
                logEmit(.info, "autopaste_local_editor_inserted chars=\(text.count)")
            } else {
                logEmit(.error, "autopaste_failed step=local_editor reason=target_gone")
            }
            return finish(PasteOutcome(pasted: inserted, refusal: nil, target: nil))
        }

        // An empty Whytap window cannot consume Paste. Do not steal focus
        // back from the editor or count the resulting system alert as delivery.
        if boundTarget?.pid == getpid(), beganWithoutField || !canReceiveDropKeys(getpid()) {
            logEmit(.error, "autopaste_failed step=focus reason=no_input_field")
            return finish(PasteOutcome(pasted: false, refusal: .noInputField, target: nil))
        }

        // The take's target is fixed for this paste: a newer take that
        // captures another app while this one waits must not redirect it.
        let generation = flushGeneration

        // One Drop paste at a time: the claim and the refusal below belong
        // to this operation alone. Its outcome is recorded before the turn
        // passes on, so a queued take can neither borrow nor overwrite it.
        await acquirePasteTurn()
        operationRefusal = nil
        operationPostedUnicode = false
        let pasted = await pasteHoldingTurn(text, formatting: formatting, target: boundTarget, generation: generation, editSelection: editSelection)
        { recipient in beforePaste?(recipient) }
        // Retry may repeat a complete take only before the first post.
        // WHY: docs/decisions/2026-12-17-clipboard-and-drop-retry.md
        let outcome = finish(PasteOutcome(
            pasted: pasted, refusal: pasted || operationPostedUnicode ? nil : operationRefusal,
            target: boundTarget, partialUnicode: !pasted && operationPostedUnicode
        ))
        releasePasteTurn()
        return outcome
    }

    private func finish(_ outcome: PasteOutcome) -> PasteOutcome {
        lastOutcome = outcome
        return outcome
    }

    private func pasteHoldingTurn(
        _ text: String,
        formatting: SmartFormattingProfile,
        target: RememberedTarget?,
        generation: Int,
        editSelection: EditSelection?,
        beforePaste: (RememberedTarget) -> Void
    ) async -> Bool {
        guard flushGeneration == generation else {
            logEmit(.error, "autopaste_failed step=paste reason=retired_by_flush")
            return false
        }

        let field = editSelection == nil ? target?.returnedField : nil
        if let field, !checkReturnedField(field, target: target) { return false }

        // Step 1: the user's clipboard to restore after the paste. A take
        // that arrives while the previous paste still waits for its read
        // waits for it (the previous target must read its own dictation)
        // and takes over its snapshot: the pasteboard then holds the
        // previous dictation, not the user's clipboard.
        let preparation = await takeOverPreviousClaim()
        guard flushGeneration == generation else {
            // The flush already gave back whatever the previous take held.
            logEmit(.error, "autopaste_failed step=paste reason=retired_by_flush")
            return false
        }
        let snapshot: PasteboardSnapshot
        let inherited: Bool
        switch preparation {
        case .changed:
            operationRefusal = .clipboardChanged
            return false
        case .remote:
            if let editSelection {
                return await insertEditPreservingRemoteCopy(text, formatting: formatting, target: target,
                                                            generation: generation, selection: editSelection)
            }
            return await insertPreservingRemoteCopy(text, formatting: formatting, target: target, generation: generation)
        case let .local(saved, handedOver):
            // Shot may have opened while waiting for the previous paste.
            if editSelection != nil, AppState.shared.screenshotActive {
                if handedOver, let claim { giveBack(claim, after: "failure") }
                return false
            }
            snapshot = saved
            inherited = handedOver
        }
        logEmit(.info, "autopaste_pasteboard_snapshotted items=\(snapshot.items.count) inherited=\(inherited)")

        // Step 2: enable the shared clipboard-suppression flag BEFORE
        // any pasteboard mutation. `ClipboardWatcher` polls
        // `NSPasteboard.changeCount` ~2× per second; without this flag
        // the watcher could capture the dictation as a clipboard history
        // entry.
        setClipboardSuppression(true)

        // Step 3: pasteboard write. If this fails the rest of the
        // pipeline is moot. Restore only on attributable evidence: the
        // writer's own clear is still the current generation (it may have
        // cleared before failing), or the earlier take's dictation is still
        // there. A count that merely moved may be another app's copy.
        // Suppression must still be cleared on the failure path.
        _ = writeLedger.takeFailedWrite()
        let written: (before: Int, after: Int)?
        let plainText: String
        if formatting.usesRichPaste, let richPasteboardWrite, let rich = SmartRichTextPaste.make(text) {
            plainText = rich.plainText
            written = richPasteboardWrite(rich)
        } else {
            plainText = text
            written = pasteboardWrite(text)
        }
        guard let counts = written else {
            let ownClear = writeLedger.takeFailedWrite()
            logEmit(.error, "autopaste_failed step=pasteboard reason=write_returned_nil")
            let previous = inherited ? claim : nil
            if claim != nil { claim = nil }
            // The generation that justifies a restore: this write's own
            // clear, or the previous take's dictation.
            var justified: Int?
            if let ownClear, currentChangeCount() == ownClear {
                justified = ownClear
            } else if let previous, clipboardIsOwned(by: previous) {
                justified = previous.ownedChangeCount
            }
            // The checks above read the pasteboard; anything that arrived
            // meanwhile is newer. Re-check right before restoring.
            if let justified, currentChangeCount() == justified {
                pasteboardRestore(snapshot)
                suppressClipboardThrough(currentChangeCount())
            } else if ownClear != nil || inherited {
                logEmit(.info, "autopaste_pasteboard_restore_skipped reason=replaced after=failure")
            }
            setClipboardSuppression(false)
            return false
        }
        logEmit(.info, "autopaste_clipboard_updated before=\(counts.before) after=\(counts.after) chars=\(text.count)")

        // Drop owns exactly the generation its own write produced. The
        // watcher's skip-through threshold covers only that write, and
        // the flag drops: a copy the user makes from here on is recorded
        // and is never pasted or overwritten by Drop.
        suppressClipboardThrough(counts.after)
        setClipboardSuppression(false)
        let claim = ClipboardClaim(snapshot: snapshot, plainText: plainText, ownedChangeCount: counts.after)
        self.claim = claim
        guard currentChangeCount() == counts.after else {
            self.claim = nil
            operationRefusal = .clipboardChanged
            logEmit(.error, "autopaste_failed step=pasteboard reason=replaced_after_write")
            return false
        }

        // Step 4: Post Event permission status, advisory only. On Tahoe
        // adhoc-signed builds `CGPreflightPostEventAccess` returns false
        // even when CGEvent.post works (Accessibility grant is sufficient
        // in practice; there is no separate "Post Event" pane in System
        // Settings on Tahoe consumer macOS). Log for diagnosis but
        // proceed — if the post is genuinely blocked, it no-ops silently
        // and the snapshot restore at the end still runs.
        if !permissionGranted(false) {
            logEmit(.info, "autopaste_post_event_preflight_false advisory=true")
        }

        // Step 5: wait for modifiers to release. Most common failure mode
        // for the user is Option still held from the hotkey when the model
        // returns; without this wait, Cmd+V becomes Cmd+Opt+V.
        guard let modifierWaitMs = await waitUntilModifiersReleased() else {
            logEmit(.error, "autopaste_failed step=modifiers reason=timeout")
            // Give the clipboard back so the dictation does not linger,
            // unless something newer already replaced it.
            giveBack(claim, after: "failure")
            return false
        }
        logEmit(.info, "autopaste_modifiers_released wait_ms=\(Int(modifierWaitMs))")

        // Qualify before activation. Edit, rich content, held modifiers and
        // a missing or changing recipient keep the full publication wait.
        // WHY: docs/decisions/2026-12-24-drop-stop-paste-latency.md
        let publishedInPlace = editSelection == nil && !formatting.usesRichPaste
            && modifierWaitMs < Self.modifierPollIntervalMs && canShortenTextWait(counts.after)
            && target.map { !isTerminated($0.pid) && frontmostAppInfo()?.pid == $0.pid } == true

        // Step 6: restore focus to the take's target. If that app died or
        // no target was remembered, skip; paste lands wherever focus
        // currently is (acceptable degradation).
        let alreadyFrontmost = if editSelection == nil {
            await restoreTargetFocusIfNeeded(target)
        } else {
            false
        }
        let frontmostBeforeSettle = frontmostAppInfo()

        // Step 7: only skip the focus delay when both samples agree on a
        // live target and no activation was needed.
        if !alreadyFrontmost || frontmostBeforeSettle?.pid != target?.pid || Task.isCancelled {
            await asyncSleepMs(UInt64(Self.postFocusSettleMs))
        }

        // Step 8: yield the main thread so clipboard managers requesting
        // the promised data now do not count as a read after Cmd+V.
        let shortWait = publishedInPlace && frontmostBeforeSettle?.pid == target?.pid && !Task.isCancelled
        let settleMs = shortWait ? Self.publishedTextSettleMs : Self.postWriteSettleMs
        await asyncSleepMs(UInt64(settleMs))

        // Only an ordinary Drop that stayed in place can recover its Edit
        // anchor. All paste checks still run after this synchronous read.
        if editSelection == nil, alreadyFrontmost, let target,
           frontmostBeforeSettle?.pid == target.pid, !Task.isCancelled,
           flushGeneration == generation, self.claim === claim {
            beforePaste(target)
        }

        // Step 9: the posting boundary. The settle above lets the world
        // move: the app may be quitting (the clipboard was given back),
        // the clipboard may hold something newer, or the target may have
        // lost focus to another app, which would receive the global Cmd+V.
        guard self.claim === claim else {
            logEmit(.error, "autopaste_failed step=paste reason=clipboard_given_back")
            return false
        }
        if let field, !checkReturnedField(field, target: target) {
            giveBack(claim, after: "failure")
            return false
        }
        guard clipboardIsOwned(by: claim) else {
            self.claim = nil
            operationRefusal = .clipboardChanged
            logEmit(.error, "autopaste_failed step=pasteboard reason=replaced_before_paste")
            return false
        }
        guard flushGeneration == generation else {
            logEmit(.error, "autopaste_failed step=paste reason=retired_by_flush")
            giveBack(claim, after: "flush")
            return false
        }
        // One foreground sample decides both the focus check and the
        // recipient. A live target must hold focus: if it lost focus in
        // the settle, or could not be brought to the front at all, nothing
        // is pasted into whichever app is in front instead; the take stops
        // with its text kept for Retry. Only without a target, or when the
        // target quit, does the paste go where focus is (fallback).
        // WHY: .project-docs/decisions/2026-11-27-drop-paste-restore-on-read.md
        let frontmostAtBoundary = frontmostAppInfo()
        let liveTarget = target.flatMap { isTerminated($0.pid) ? nil : $0 }
        if field != nil, liveTarget == nil {
            operationRefusal = .targetNotInFront
            giveBack(claim, after: "failure")
            return false
        }
        if let liveTarget, frontmostAtBoundary?.pid != liveTarget.pid {
            let lostInSettle = frontmostBeforeSettle?.pid == liveTarget.pid
            logEmit(.error, "autopaste_failed step=focus reason=\(lostInSettle ? "target_lost_focus" : "target_not_frontmost")")
            operationRefusal = .targetNotInFront
            giveBack(claim, after: "failure")
            return false
        }
        let recipient = frontmostAtBoundary
        if let recipient, !canReceiveDropKeys(recipient.pid) {
            operationRefusal = recipient.pid == getpid() ? .noInputField : .whytapHasFocus
            logEmit(.error, "autopaste_failed step=focus reason=keyboard_unavailable")
            giveBack(claim, after: "failure")
            return false
        }
        // Step 10: post Cmd+V. Explicit Command-down → V-down → V-up →
        // Command-up sequence with usleep gaps — `CGEvent.flags = .maskCommand`
        // alone is not enough on every app (friend's empirical note). The
        // app frontmost now receives it; ownership and that recipient are
        // checked again right before V-down.
        if let editSelection {
            // WHY: docs/decisions/2026-12-19-drop-edit.md
            guard let liveTarget, !Task.isCancelled, await editSelection.prepare() else {
                logEmit(.info, "autopaste_edit_stopped step=selection")
                giveBack(claim, after: "failure")
                return false
            }
            guard !Task.isCancelled, flushGeneration == generation, self.claim === claim,
                  currentChangeCount() == claim.ownedChangeCount,
                  flagsState().intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty,
                  await postCmdV(to: liveTarget, expectedChangeCount: claim.ownedChangeCount, editSelection: editSelection)
            else {
                giveBack(claim, after: "failure")
                return false
            }
        } else if !postDropCmdV(recipient: recipient, claim: claim, field: field) {
            return false
        }
        let readsAtPaste = readMonitor.readCount
        logEmit(.info, "autopaste_posted_cmdv settle_ms=\(settleMs)")

        // Step 11: give the clipboard back once the target has read the
        // dictation. A fixed delay lost the race against busy Chromium
        // renderers, which read the pasteboard only when the page handles
        // the paste event.
        // WHY: .project-docs/decisions/2026-11-27-drop-paste-restore-on-read.md
        claim.task = Task { @MainActor [weak self] in
            await self?.runPendingRestore(claim, readsAtPaste: readsAtPaste)
        }
        return true
    }

    /// Gives the user's clipboard back now if a Drop paste still holds it,
    /// before or after its Cmd+V. A paste that has not posted Cmd+V yet
    /// then stops. Called when the app terminates.
    func flushPendingRestore() {
        flushGeneration += 1
        guard let claim else { return }
        claim.task?.cancel()
        giveBack(claim, after: "flush")
    }

    /// Drop's global Cmd+V. Before V-down — the event that pastes — the
    /// clipboard must still hold this take's dictation and `recipient`
    /// must still be frontmost; otherwise Command is released, nothing is
    /// pasted and the clipboard comes back if it is still Drop's. After
    /// V-down the paste is delivered and the sequence completes.
    /// WHY: .project-docs/decisions/2026-11-27-drop-paste-restore-on-read.md
    private func postDropCmdV(recipient: RememberedTarget?, claim: ClipboardClaim, field: ReturnedField?) -> Bool {
        guard !Task.isCancelled else {
            giveBack(claim, after: "failure")
            return false
        }
        postEvent(Self.commandKeyCode, true, [])
        sleepUs(Self.keyEventGapUs)
        let fieldReady = field.map { checkReturnedField($0, target: recipient) } ?? true
        // Fixed order: ownership (may read the pasteboard), foreground,
        // ownership again (change count), foreground last. Every check is
        // followed by one of the other kind except the last, which is the
        // recipient: a wrong app receiving the dictation is the worse
        // outcome. A clipboard change after the last change-count compare
        // is an accepted residual window (sub-microsecond in-process; the
        // target's own later read is outside any check anyway).
        // WHY: .project-docs/decisions/2026-11-27-drop-paste-restore-on-read.md
        let ownedFirst = self.claim === claim && clipboardIsOwned(by: claim)
        let frontFirst = frontmostAppInfo()?.pid
        let owned = ownedFirst && self.claim === claim && currentChangeCount() == claim.ownedChangeCount
        let frontLast = frontmostAppInfo()?.pid
        let sameApp = recipient.map { frontFirst == $0.pid && frontLast == $0.pid } ?? true
        let keyboardReady = sameApp && (recipient.map { canReceiveDropKeys($0.pid) } ?? true)
        guard keyboardReady, fieldReady, owned, !Task.isCancelled else {
            postEvent(Self.commandKeyCode, false, [])
            if self.claim !== claim {
                logEmit(.error, "autopaste_failed step=paste reason=clipboard_given_back")
            } else if !owned {
                self.claim = nil
                operationRefusal = .clipboardChanged
                logEmit(.error, "autopaste_failed step=pasteboard reason=replaced_before_paste")
            } else {
                if !sameApp {
                    operationRefusal = .targetNotInFront
                    logEmit(.error, "autopaste_failed step=focus reason=recipient_lost_focus")
                } else if !keyboardReady {
                    operationRefusal = recipient?.pid == getpid() ? .fieldChanged : .whytapHasFocus
                    logEmit(.error, "autopaste_failed step=focus reason=keyboard_unavailable")
                }
                giveBack(claim, after: "failure")
            }
            return false
        }
        postEvent(Self.vKeyCode, true, .maskCommand)
        sleepUs(Self.keyEventGapUs)
        postEvent(Self.vKeyCode, false, .maskCommand)
        sleepUs(Self.keyEventGapUs)
        postEvent(Self.commandKeyCode, false, [])
        return true
    }

    /// Waits until the pending clipboard restore (if any) has finished.
    func waitForPendingRestore() async {
        await claim?.task?.value
    }

    var hasPendingRestore: Bool { claim != nil }

    private func acquirePasteTurn() async {
        guard pasteTurnBusy else {
            pasteTurnBusy = true
            return
        }
        await withCheckedContinuation { pasteTurnWaiters.append($0) }
    }

    private func releasePasteTurn() {
        if pasteTurnWaiters.isEmpty {
            pasteTurnBusy = false
        } else {
            pasteTurnWaiters.removeFirst().resume()
        }
    }

    /// These composers can acknowledge AXSelectedText without inserting it.
    /// Pick one writer before touching the field, including for a repeat.
    /// WHY: docs/decisions/2026-12-16-drop-remote-clipboard.md
    private enum RemoteWriter {
        case accessibility, unicode, browserUnicode

        init(_ bundleID: String?) {
            switch bundleID {
            case "com.openai.codex": self = .unicode
            case "company.thebrowser.dia": self = .browserUnicode
            default: self = .accessibility
            }
        }
    }

    /// An Edit with no safe clipboard snapshot stays bound to the original
    /// field. Never reactivate an app or look up a fresh insertion target.
    /// WHY: docs/decisions/2026-12-19-drop-edit.md
    private func insertEditPreservingRemoteCopy(
        _ text: String, formatting: SmartFormattingProfile, target: RememberedTarget?,
        generation: Int, selection: EditSelection
    ) async -> Bool {
        guard let target, target.pid > 0 else { return false }
        func ready() -> Bool {
            !Task.isCancelled && flushGeneration == generation && !isTerminated(target.pid)
                && frontmostAppInfo()?.pid == target.pid
                && flagsState().intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
        }
        func prepare() async -> Bool {
            guard await waitUntilModifiersReleased() != nil, ready(), await selection.prepare(),
                  ready(), selection.isCurrent(), ready() else {
                logEmit(.info, "autopaste_edit_stopped step=direct_selection")
                return false
            }
            return true
        }

        let plain = formatting.usesRichPaste ? SmartRichTextPaste.make(text)?.plainText ?? text : text
        guard RemoteWriter(targetBundleID(target.pid)) != .accessibility else {
            guard let insert = selection.insertDirect, await prepare() else { return false }
            selection.willPost?()
            return insert(plain)
        }

        // Replacing a selection in multiple events could delete the original
        // and leave only a partial result. Only a verified append can stream.
        let payload = !selection.allowsChunkedInsertion && plain.utf16.count > DropUnicodeInput.eventLimit
            ? selection.singleEventCorrection?() ?? plain : plain
        guard let chunks = DropUnicodeInput.chunks(payload),
              chunks.count == 1 || (selection.allowsChunkedInsertion && selection.acceptsPrefix != nil) else {
            logEmit(.info, "autopaste_edit_stopped step=unicode_preflight")
            return false
        }
        guard await prepare() else { return false }
        var sent = ""
        for chunk in chunks {
            if !sent.isEmpty {
                await asyncSleepMs(5)
                guard ready(), let acceptsPrefix = selection.acceptsPrefix,
                      await acceptsPrefix(sent), ready() else {
                    logEmit(.info, "autopaste_edit_stopped step=unicode_prefix")
                    return false
                }
            }
            // Unicode event creation can fail before either key event.
            // Unlike AX, false guarantees that nothing has been sent.
            guard postUnicode(chunk, target.pid) else { return false }
            if sent.isEmpty { selection.willPost?() }
            operationPostedUnicode = true
            sent += chunk
        }
        logEmit(.info, "autopaste_edit_unicode_posted")
        return true
    }

    /// A returned field must remain in front. Never activate a replacement
    /// window, use the dead-target fallback or redirect a Retry to another app.
    private func checkReturnedField(_ field: ReturnedField, target: RememberedTarget?) -> Bool {
        guard !Task.isCancelled else { return false }
        guard let target, !isTerminated(target.pid), frontmostAppInfo()?.pid == target.pid else {
            operationRefusal = .targetNotInFront
            return false
        }
        guard canReceiveDropKeys(target.pid) else {
            operationRefusal = .whytapHasFocus
            logEmit(.error, "autopaste_failed step=focus reason=keyboard_unavailable")
            return false
        }
        guard field.focused() else {
            operationRefusal = .fieldChanged
            logEmit(.error, "autopaste_failed step=focus reason=field_changed")
            return false
        }
        return !Task.isCancelled
    }

    /// Leave Universal Clipboard available for a manual paste. Choose one
    /// insertion method before writing to avoid double delivery.
    // WHY: docs/decisions/2026-12-16-drop-remote-clipboard.md
    private func insertPreservingRemoteCopy(
        _ text: String, formatting: SmartFormattingProfile, target: RememberedTarget?, generation: Int
    ) async -> Bool {
        guard let target, !isTerminated(target.pid) else {
            operationRefusal = .targetNotInFront
            return false
        }
        let writer = RemoteWriter(targetBundleID(target.pid))
        // A tab change can leave the same browser PID in front. Bind the
        // original field before settling and recheck it before every event.
        let sameField = writer == .browserUnicode ? browserFieldFocus(target.pid) : nil
        guard writer != .browserUnicode || sameField != nil,
              await waitUntilModifiersReleased() != nil else {
            operationRefusal = .remoteClipboard
            return false
        }
        guard !isTerminated(target.pid) else {
            operationRefusal = .targetNotInFront
            return false
        }
        let field = target.returnedField
        if field == nil { await restoreTargetFocusIfNeeded(target) }
        await asyncSleepMs(UInt64(Self.postFocusSettleMs))
        guard flushGeneration == generation, !Task.isCancelled else { return false }
        let plain = formatting.usesRichPaste ? SmartRichTextPaste.make(text)?.plainText ?? text : text
        guard frontmostAppInfo()?.pid == target.pid else {
            operationRefusal = .targetNotInFront
            return false
        }
        if writer != .accessibility {
            guard let chunks = DropUnicodeInput.chunks(plain) else {
                operationRefusal = .remoteClipboard
                return false
            }
            for (index, chunk) in chunks.enumerated() {
                if index > 0 { await asyncSleepMs(5) }
                guard flushGeneration == generation, !Task.isCancelled else { return false }
                if let field, !checkReturnedField(field, target: target) { return false }
                guard !isTerminated(target.pid), frontmostAppInfo()?.pid == target.pid,
                      sameField?() != false else {
                    operationRefusal = .targetNotInFront
                    return false
                }
                guard flagsState().intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty,
                      postUnicode(chunk, target.pid) else {
                    operationRefusal = .remoteClipboard
                    return false
                }
                operationPostedUnicode = true
            }
            logEmit(.info, "autopaste_remote_unicode_posted")
            return true
        }
        if let field, !checkReturnedField(field, target: target) { return false }
        guard directInsert(plain, target.pid) else {
            operationRefusal = .remoteClipboard
            return false
        }
        return true
    }

    private enum PastePreparation {
        case local(PasteboardSnapshot, inherited: Bool)
        case remote
        case changed
    }

    private func takeOverPreviousClaim() async -> PastePreparation {
        if let previous = claim {
            if previous.task != nil {
                previous.successorWaiting = true
                logEmit(.info, "autopaste_waiting_for_previous_paste")
                await previous.task?.value
            }
            // A handed-over claim stays registered until this take's write
            // replaces it, so a flush in between still gives it back.
            if claim === previous, previous.handedOver, clipboardIsOwned(by: previous) {
                return .local(previous.snapshot, inherited: true)
            }
            if claim === previous { claim = nil }
        }
        let before = currentChangeCount()
        let snapshot = pasteboardSnapshot()
        guard before == currentChangeCount() else { return .changed }
        guard let snapshot else { return .remote }
        return .local(snapshot, inherited: false)
    }

    /// Whether the clipboard still holds this claim's dictation. Another
    /// Whytap feature that snapshots the clipboard, writes its own content
    /// and writes the snapshot back (selection capture, a failed Shot text
    /// copy) leaves the dictation with a new change count: it is recognised
    /// by content (transient marker and the same text) and adopted, so the
    /// user's clipboard still comes back. Anything else is foreign.
    private func clipboardIsOwned(by claim: ClipboardClaim) -> Bool {
        let count = currentChangeCount()
        if count == claim.ownedChangeCount { return true }
        if count == claim.foreignChangeCount { return false }
        let marker = PromisedPasteboardPayload.transientMarker.rawValue
        let text = Data(claim.plainText.utf8)
        guard let snapshot = pasteboardSnapshot() else { return false }
        let holdsDictation = snapshot.items.contains { item in
            item[marker] != nil && item[NSPasteboard.PasteboardType.string.rawValue] == text
        }
        // The snapshot itself must not have raced another write.
        guard currentChangeCount() == count else { return false }
        if holdsDictation {
            claim.ownedChangeCount = count
            claim.foreignChangeCount = nil
            suppressClipboardThrough(count)
            logEmit(.info, "autopaste_pasteboard_reclaimed change_count=\(count)")
            return true
        }
        claim.foreignChangeCount = count
        return false
    }

    /// Ends `claim` and restores its snapshot if the clipboard still holds
    /// its dictation; newer content is left alone.
    private func giveBack(_ claim: ClipboardClaim, after reason: String, detail: String = "") {
        guard self.claim === claim else { return }
        self.claim = nil
        guard clipboardIsOwned(by: claim) else {
            logEmit(.info, "autopaste_pasteboard_restore_skipped reason=replaced after=\(reason)")
            return
        }
        claim.restoredChangeCount = restoreClipboard(claim.snapshot, after: reason, detail: detail)
    }

    /// Waits for the target to read the dictation, then restores the
    /// snapshot, or hands it to a newer take waiting to write. Never
    /// restores over foreign content (a user copy must not be clobbered);
    /// it keeps watching for a round trip that puts the dictation back
    /// until the deadline.
    private func runPendingRestore(_ claim: ClipboardClaim, readsAtPaste: Int) async {
        let timing = restoreTiming
        let startMs = nowMs()
        var sleptMs: UInt64 = 0
        var seenReads = readsAtPaste
        var lastReadAtMs: UInt64?
        while true {
            await asyncSleepMs(timing.pollMs)
            sleptMs += timing.pollMs
            guard self.claim === claim, !Task.isCancelled else { return }
            let clockMs = nowMs()
            let elapsedMs = max(sleptMs, clockMs >= startMs ? clockMs - startMs : 0)
            let deadlineMs = timing.fallbackMs + timing.afterReadMs
            guard clipboardIsOwned(by: claim) else {
                if claim.successorWaiting || elapsedMs >= deadlineMs {
                    self.claim = nil
                    logEmit(.info, "autopaste_pasteboard_restore_skipped reason=replaced wait_ms=\(elapsedMs)")
                    return
                }
                continue
            }
            let reads = readMonitor.readCount
            if reads != seenReads {
                seenReads = reads
                lastReadAtMs = elapsedMs
            }
            let readSettled = lastReadAtMs.map { elapsedMs - $0 >= timing.afterReadMs } ?? false
            let timedOut = lastReadAtMs == nil && elapsedMs >= timing.fallbackMs
            guard readSettled || timedOut || elapsedMs >= deadlineMs else { continue }
            let detail = " wait_ms=\(elapsedMs) reads=\(seenReads - readsAtPaste)"
            if claim.successorWaiting {
                claim.handOver()
                logEmit(.info, "autopaste_pasteboard_handed_over after=\(readSettled ? "read" : "timeout")\(detail)")
                return
            }
            giveBack(claim, after: readSettled ? "read" : "timeout", detail: detail)
            return
        }
    }

    /// Restores `snapshot` while the clipboard watcher is suppressed, then
    /// raises its skip-through threshold to the post-restore change count
    /// BEFORE clearing the flag: the watcher's next 500 ms poll may come
    /// after the flag is cleared, and must not record the restored
    /// clipboard as a fresh "user copy".
    @discardableResult
    private func restoreClipboard(_ snapshot: PasteboardSnapshot, after reason: String, detail: String = "") -> Int {
        setClipboardSuppression(true)
        pasteboardRestore(snapshot)
        logEmit(.info, "autopaste_pasteboard_restored after=\(reason)\(detail)")
        let postRestoreCount = currentChangeCount()
        suppressClipboardThrough(postRestoreCount)
        logEmit(.info, "autopaste_clipboard_suppress_through=\(postRestoreCount)")
        setClipboardSuppression(false)
        return postRestoreCount
    }

    /// A History action owns the same turn as Drop through its final read
    /// and optional restore. Let a previous Drop return the clipboard first.
    /// Do not replace a user copy made during the wait.
    func withHistoryPasteTurn(
        into target: RememberedTarget,
        perform: @MainActor (_ canWrite: @escaping @MainActor () -> Bool) async -> Void
    ) async {
        let generation = flushGeneration
        let initialCount = currentChangeCount()
        let previous = claim
        await acquirePasteTurn()
        defer { releasePasteTurn() }
        let pending = claim ?? previous
        await waitForPendingRestore()
        guard !Task.isCancelled, flushGeneration == generation, claim == nil,
              currentChangeCount() == (pending?.restoredChangeCount ?? initialCount),
              isSeriesTargetCurrent(target, requireFrontmost: true) else { return }
        // Recheck after snapshotting and between groups. A flush while a
        // reader is consuming the previous group retires the whole series.
        await perform {
            !Task.isCancelled && self.flushGeneration == generation
                && self.isSeriesTargetCurrent(target, requireFrontmost: true)
                && target.returnedField?.focused() != false
        }
    }

    // MARK: - Series bound to one target

    /// Whether a paste series that started for `target` may continue: the
    /// app is still running and no later capture (Drop, History reopened in
    /// another app) replaced it as the remembered target.
    /// WHY: .project-docs/decisions/2026-11-22-history-multi-paste.md
    /// With `requireFrontmost`, the target must also still have focus: a
    /// later paste of the series never takes focus back from where the user
    /// moved it.
    func isSeriesTargetCurrent(_ target: RememberedTarget, requireFrontmost: Bool = false) -> Bool {
        guard remembered?.pid == target.pid, !isTerminated(target.pid) else { return false }
        return !requireFrontmost || frontmostAppInfo()?.pid == target.pid
    }

    /// One History paste. Posts no Cmd+V unless the target is current and frontmost
    /// after the focus restore. Returns `false` without any key event then,
    /// so the caller stops the rest of the series. Only the series' first
    /// paste restores focus to the target (`restoringFocus`); later ones need
    /// it to have kept focus.
    ///
    /// `expectedChangeCount` is the generation the series itself wrote. If
    /// anything else replaced it while modifiers were released or focus was
    /// restored (a user copy, Universal Clipboard), no V-down is sent: the
    /// target would paste content that is not the series'.
    func pasteAlreadyOnPasteboard(
        into target: RememberedTarget,
        restoringFocus: Bool,
        expectedChangeCount: Int,
        heldDropModifiers: CGEventFlags = []
    ) async -> Bool {
        let generation = flushGeneration
        if !permissionGranted(false) {
            logEmit(.info, "autopaste_post_event_preflight_false advisory=true")
        }
        guard await waitUntilModifiersReleased(ignoring: heldDropModifiers) != nil else {
            logEmit(.error, "autopaste_failed step=modifiers reason=timeout context=series")
            return false
        }
        guard !Task.isCancelled, generation == flushGeneration, isSeriesTargetCurrent(target) else {
            logEmit(.info, "autopaste_series_stopped reason=target_changed")
            return false
        }
        if restoringFocus { await restoreTargetFocusIfNeeded(target) }
        guard frontmostAppInfo()?.pid == target.pid else {
            logEmit(.info, "autopaste_series_stopped reason=focus_not_restored")
            return false
        }
        await asyncSleepMs(UInt64(Self.postFocusSettleMs))
        await asyncSleepMs(UInt64(Self.postWriteSettleMs))
        guard !Task.isCancelled, generation == flushGeneration,
              await postCmdV(to: target, expectedChangeCount: expectedChangeCount,
                             heldDropModifiers: heldDropModifiers) else { return false }
        logEmit(.info, "autopaste_posted_cmdv context=series")
        return true
    }

    /// Whether the series' target can take the next key event right now.
    private func seriesRecipientReady(_ target: RememberedTarget) -> Bool {
        isSeriesTargetCurrent(target, requireFrontmost: true) && canReceiveDropKeys(target.pid)
    }

    /// Four-event Cmd+V addressed to the
    /// target process instead of the global HID stream, with the recipient
    /// checked before every event. Focus moving to another app between two
    /// events (the 12 ms gaps) can then never route a V-down there. A check
    /// that fails before V-down releases Command in the target and stops; a
    /// target that quit by the end does not count as delivered.
    /// WHY: .project-docs/decisions/2026-11-22-history-multi-paste.md
    private func postCmdV(to target: RememberedTarget, expectedChangeCount: Int,
                          editSelection: EditSelection? = nil,
                          heldDropModifiers: CGEventFlags = []) async -> Bool {
        let generation = flushGeneration
        let steps: [(CGKeyCode, Bool, CGEventFlags)] = [
            (Self.commandKeyCode, true, []),
            (Self.vKeyCode, true, .maskCommand),
            (Self.vKeyCode, false, .maskCommand),
            (Self.commandKeyCode, false, []),
        ]
        for (index, step) in steps.enumerated() {
            if index > 0 {
                if editSelection == nil { await asyncSleepMs(UInt64(Self.keyEventGapUs / 1000)) }
                else { sleepUs(Self.keyEventGapUs) }
            }
            // History may yield during the gaps. Check field identity first,
            // then sample ownership and foreground immediately before V-down.
            if index <= 1, editSelection == nil,
               Task.isCancelled || generation != flushGeneration
                || !flagsState().intersection(SpaceHoldMonitor.functionalModifierMask).subtracting(heldDropModifiers).isEmpty
                || (index == 1 && target.returnedField?.focused() == false) {
                if index == 1 { postEventToPid(Self.commandKeyCode, false, [], target.pid) }
                return false
            }
            if index == 1, let editSelection, Task.isCancelled || !editSelection.isCurrent() {
                logEmit(.info, "autopaste_edit_stopped step=selection_changed")
                postEventToPid(Self.commandKeyCode, false, [], target.pid)
                return false
            }
            // Up to V-down the pasteboard must still hold the series' write.
            if index <= 1, currentChangeCount() != expectedChangeCount {
                if index == 1 { postEventToPid(Self.commandKeyCode, false, [], target.pid) }
                logEmit(.info, "autopaste_series_stopped reason=pasteboard_replaced step=\(index)")
                return false
            }
            let ready = editSelection == nil ? seriesRecipientReady(target)
                : (!isTerminated(target.pid) && frontmostAppInfo()?.pid == target.pid)
            guard ready else {
                // Release what this sequence pressed, in the target only.
                if index == 2 { postEventToPid(Self.vKeyCode, false, .maskCommand, target.pid) }
                if index >= 1 && index <= 3 { postEventToPid(Self.commandKeyCode, false, [], target.pid) }
                let pasted = index >= 2
                logEmit(.info, "autopaste_series_stopped reason=recipient_lost_during_cmdv step=\(index)")
                // A V-down already went to the target; anything else is undelivered.
                return pasted && !isTerminated(target.pid)
            }
            // A clipboard change during the last foreground / keyboard
            // check must not make History paste another owner's data.
            if index == 1, editSelection == nil,
               currentChangeCount() != expectedChangeCount || frontmostAppInfo()?.pid != target.pid {
                postEventToPid(Self.commandKeyCode, false, [], target.pid)
                return false
            }
            if index == 1 { editSelection?.willPost?() }
            postEventToPid(step.0, step.1, step.2, target.pid)
        }
        guard !isTerminated(target.pid) else {
            logEmit(.info, "autopaste_series_stopped reason=target_quit_after_cmdv")
            return false
        }
        return true
    }

    // MARK: - Pipeline steps

    /// Polls modifier flags every `modifierPollIntervalMs` up to
    /// `modifierWaitBudgetMs`. Returns the elapsed wait in ms on success,
    /// or `nil` on timeout.
    private func waitUntilModifiersReleased(ignoring held: CGEventFlags = []) async -> UInt64? {
        let watched: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let start = nowMs()
        let deadline = start + Self.modifierWaitBudgetMs
        var polls = Self.modifierWaitBudgetMs / Self.modifierPollIntervalMs

        while true {
            let flags = flagsState()
            if flags.intersection(watched).subtracting(held).isEmpty {
                return nowMs() - start
            }
            let nowValue = nowMs()
            if nowValue >= deadline || polls == 0 || Task.isCancelled {
                return nil
            }
            await asyncSleepMs(Self.modifierPollIntervalMs)
            polls -= 1
        }
    }

    /// Returns true only if the live target was already in front.
    @discardableResult
    private func restoreTargetFocusIfNeeded(_ target: RememberedTarget?) async -> Bool {
        let from = frontmostAppInfo()
        let fromName = from?.name ?? "(unknown)"

        guard let target else {
            logEmit(.info, "autopaste_focus_restored from=\(fromName) to=(no_target)")
            return false
        }

        if isTerminated(target.pid) {
            logEmit(.info, "autopaste_focus_restored from=\(fromName) to=(terminated)")
            return false
        }

        if from?.pid == target.pid {
            // Focus already on the target — nothing to do.
            logEmit(.info, "autopaste_focus_restored from=\(fromName) to=\(target.name)")
            return true
        }

        // An external field confirmed under Tasks must stay in front on its own.
        if target.returnedField == nil {
            _ = activate(target.pid)
            let deadline = nowMs() + Self.focusRestoreBudgetMs
            var polls = Self.focusRestoreBudgetMs / Self.focusRestorePollIntervalMs
            while frontmostAppInfo()?.pid != target.pid && nowMs() < deadline,
                  polls > 0, !Task.isCancelled, !isTerminated(target.pid) {
                await asyncSleepMs(Self.focusRestorePollIntervalMs)
                polls -= 1
            }
        }

        let to = frontmostAppInfo()
        logEmit(.info, "autopaste_focus_restored from=\(fromName) to=\(to?.name ?? "(unknown)")")
        return false
    }

    // MARK: - Production defaults

    /// A click on a Tasks button can leave its nonactivating panel key
    /// while Workspace still names the external app. Only yield an idle
    /// panel at take start, never a new keyboard owner during delivery.
    private static func returnPassiveTasksFocus(_ pid: pid_t) -> ReturnedField? {
        guard let panel = DropLocalEditor.keyWindow as? TodoFloatingPanel,
              !NSApp.isActive, NSEvent.pressedMouseButtons == 0, canYieldTasksPanel(panel),
              NSApp.target(forAction: #selector(NSText.paste(_:))) == nil,
              let field = DropEditTarget.Field.focusedField(pid: pid, requireWindow: true),
              DropLocalEditor.keyWindow === panel, canYieldTasksPanel(panel)
        else { return nil }
        panel.resignKey()
        return ReturnedField(field.focused)
    }

    static func canYieldTasksPanel(_ panel: TodoFloatingPanel) -> Bool {
        panel.styleMask.contains(.nonactivatingPanel) && panel.attachedSheet == nil
            && !panel.drag.active && panel.resize == nil
            && !(panel.firstResponder is NSText) && !(panel.firstResponder is NSTextField)
    }

    /// During an activation change Workspace can still name our passive
    /// panel. Require the system keyboard owner and its editor to agree.
    /// No text or selection contents are requested.
    private static func systemFocusedEditorApp() -> RememberedTarget? {
        guard DropLocalEditor.keyWindow == nil, !IsSecureEventInputEnabled() else { return nil }
        let system = AXUIElementCreateSystemWide()
        func focused(_ attribute: String) -> AXUIElement? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(system, attribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        var pid: pid_t = 0
        guard let app = focused(kAXFocusedApplicationAttribute),
              AXUIElementGetPid(app, &pid) == .success, pid > 0, pid != getpid(),
              let running = NSRunningApplication(processIdentifier: pid), !running.isHidden,
              let name = running.localizedName, let element = focused(kAXFocusedUIElementAttribute),
              let field = DropEditTarget.Field.editor(element, pid: pid, focused: {
                  guard let current = focused(kAXFocusedUIElementAttribute) else { return false }
                  return CFEqual(current, element)
              }), field.focused() else { return nil }
        return RememberedTarget(pid: pid, name: name)
    }

    private static func defaultFrontmostAppInfo() -> RememberedTarget? {
        guard
            let app = NSWorkspace.shared.frontmostApplication,
            let name = app.localizedName
        else {
            return nil
        }
        return RememberedTarget(pid: app.processIdentifier, name: name)
    }

    private static func defaultActivate(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            return false
        }
        return app.activate(options: [])
    }

    private static func defaultIsTerminated(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            return true
        }
        return app.isTerminated
    }

    /// Publishes dictated plain text as promised data (see
    /// `PromisedPasteboardPayload`). A named pasteboard is injectable for
    /// validation without touching the user's clipboard.
    static func writePromisedText(
        _ text: String,
        to pasteboard: NSPasteboard,
        reads: PasteboardReadMonitor,
        ledger: PasteboardWriteLedger? = nil
    ) -> (before: Int, after: Int)? {
        PromisedPasteboardPayload.write([.string: Data(text.utf8)], to: pasteboard, reads: reads, ledger: ledger)
    }

    /// A named pasteboard is injectable for validation without touching the
    /// user's clipboard. All flavors share the existing snapshot/restore path.
    static func writeRichContent(
        _ content: SmartRichTextPaste,
        to pasteboard: NSPasteboard,
        reads: PasteboardReadMonitor = PasteboardReadMonitor(),
        ledger: PasteboardWriteLedger? = nil
    ) -> (before: Int, after: Int)? {
        var payload: [NSPasteboard.PasteboardType: Data] = [
            .string: Data(content.plainText.utf8),
            .rtf: content.rtf,
        ]
        if let html = content.html { payload[.html] = html }
        return PromisedPasteboardPayload.write(payload, to: pasteboard, reads: reads, ledger: ledger)
    }

    private static func defaultPostEventToPid(_ keyCode: CGKeyCode, _ down: Bool, _ flags: CGEventFlags, _ pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        targetedKeyEvent(keyCode, down, flags, source: source)?.postToPid(pid)
    }

    /// Build separately so tests can check tagging and flags without posting.
    static func targetedKeyEvent(_ keyCode: CGKeyCode, _ down: Bool, _ flags: CGEventFlags,
                                 source: CGEventSource?) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else {
            return nil
        }
        // A held Drop combination must not leak Option/Control into Cmd+V.
        event.flags = flags
        // The Drop monitor can still be armed for History or a voice edit.
        event.setIntegerValueField(.eventSourceUserData, value: SpaceHoldMonitor.syntheticEventTag)
        return event
    }

    private static func defaultPostEvent(_ keyCode: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else {
            return
        }
        if !flags.isEmpty {
            event.flags = flags
        }
        event.post(tap: .cghidEventTap)
    }

}

/// Shared coordinator between `AutoPasteEngine` (writer) and
/// `ClipboardWatcher` (reader) for "ignore the pasteboard while drop is
/// in flight". The coordinator has two signals:
///
/// 1. `isSuppressed` — true while any owner holds suppression (a counted
///    hold, see `setSuppressed`). While true, every `handleChange` call on
///    the watcher skips. The drop pipeline raises a hold before any
///    pasteboard mutation and releases it after the restore.
///
/// 2. `skipThroughChangeCount` — a monotonic "skip up to" threshold.
///    The watcher polls `NSPasteboard.changeCount` every 500 ms. A
///    fast drop (write → restore) finishes in <100 ms and bumps
///    `changeCount` twice; if it completes between two polls, the
///    next poll observes the bumps but the flag is already cleared.
///    Without the threshold the watcher would record the restored
///    pasteboard as a fresh "user copy" — leaking the user's
///    pre-drop clipboard back as a Sidekey-authored history artefact.
///    The drop pipeline raises this threshold to
///    `NSPasteboard.general.changeCount` AFTER the restore and BEFORE
///    clearing the flag, so the watcher's subsequent poll skips on
///    the threshold check instead.
///
/// MainActor-isolated because both collaborators run on the main thread
/// (engine via `AutoPasteEngine`'s `@MainActor`, watcher via a
/// MainActor-bound polling timer). A singleton suffices — there is only
/// ever one drop pipeline + one watcher.
@MainActor
final class ClipboardSuppression {
    static let shared = ClipboardSuppression()

    /// Holds raised and not yet released, by every owner together. A
    /// counted hold, not a bare flag: one owner lowering its own hold
    /// (a Drop restore finishing) must not lift another owner's
    /// suppression that is still in progress.
    private(set) var holdCount: Int = 0
    var isSuppressed: Bool { holdCount > 0 }
    /// Monotonic upper bound on `changeCount` values the watcher should
    /// skip even after `isSuppressed` returns to false. `-1` means "no
    /// threshold yet"; `NSPasteboard.changeCount` is always >= 0 so the
    /// sentinel cannot collide with a real value.
    private(set) var skipThroughChangeCount: Int = -1

    init() {}

    /// `true` raises one hold, `false` releases one. Every caller pairs
    /// them; a release without a hold is ignored. Writers that know the
    /// exact generation they produced should prefer
    /// `suppressThrough(changeCount:)` right after the write: it never
    /// covers a copy the user makes afterwards.
    /// WHY: .project-docs/decisions/2026-11-28-clipboard-suppression-per-owner.md
    func setSuppressed(_ flag: Bool) {
        if flag {
            holdCount += 1
        } else if holdCount > 0 {
            holdCount -= 1
        }
    }

    /// Advance the skip-through threshold. Calls are MONOTONIC: a
    /// smaller value than the current threshold is a no-op. This
    /// protects against a second drop landing while a previous drop's
    /// restored changeCount is still above the new drop's range —
    /// the previous threshold must not rewind.
    func suppressThrough(changeCount: Int) {
        if changeCount > skipThroughChangeCount {
            skipThroughChangeCount = changeCount
        }
    }
}
