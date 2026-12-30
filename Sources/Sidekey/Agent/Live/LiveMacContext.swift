import CoreGraphics
import Foundation
import WhytapCaseKit

/// Only a current Computer Use share owns this capability. Control handles
/// expire after each action. Text the user may need on another page lasts
/// until the end of this share and never uses the general pasteboard.
// WHY: .project-docs/decisions/2026-12-26-live-mac.md
@MainActor
final class LiveMacContext {
    let display: CGDirectDisplayID
    private(set) var closed = false
    private var values: [String: String] = [:]
    private var order: [String] = []
    private(set) var shown: LiveScreenFrame?
    private var recent = [AgentFields]()
    /// The last window whose text the Agent read. A follow-up can refer to it
    /// after another app came to the front. Never saved, gone with the share.
    private(set) var page: AgentMacAccess.Page?
    var task = LiveMacTask()
    weak var work: AgentWorkTurn?
    weak var cursorPanel: LiveMacCursorPanel?
    private var presentedClick: LiveMacPointAction?
    private let editorShare = UUID()
    /// The share began for an app the Agent opened. No picture leaves the
    /// Mac until that app's window is confirmed on this display.
    var awaitsWindow = false
    static let withheld = "The requested app is not in front on the shared display. No picture is attached and nothing was attempted. "
        + "Call use_computer with its name to bring it back, or tell the user what happened."

    /// A newly opened app may be on another display, or lose focus before
    /// the first frame. Reuse the pointer's window check before sending it.
    /// False means the frame must stay on this Mac.
    // WHY: .project-docs/decisions/2026-12-28-agent-initiative.md
    func prepareForRequest(_ frame: LiveScreenFrame, continuation: Bool = false) async throws -> Bool {
        let prior = shown
        present(frame, continuation: continuation)
        guard awaitsWindow else { return true }
        // An app that has just started can be too busy to answer.
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        while let work, let mac = work.store.ports.mac, let app = work.macSubject {
            try work.validate()
            let window = try? await work.pointerBinding?.value
            try work.validate()
            guard !closed, work.liveTurn?.computer === self, work.macSubject == app,
                  mac.front() == app, mac.available() else { break }
            if let window, window.app == app, window.view?.bounds == mac.displayBounds(display) {
                awaitsWindow = false
                work.liveTurn?.stayInComputer()
                return true
            }
            guard .now < limit else { break }
            try await Task.sleep(for: .milliseconds(100))
            bindWindow(for: work)
        }
        shown = prior
        work?.pointerBinding?.cancel()
        work?.pointerBinding = nil
        return false
    }

    /// Once the UI has changed, the next decision needs the current view.
    /// Keep original command frames locally for explicit Shot requests.
    func stepFrame(_ batch: LiveScreen.Batch, continuation: Bool) -> LiveScreenFrame? {
        guard !closed, work?.followsDisplay == true else { return nil }
        return continuation ? shown : batch.update ?? batch.command.last
    }

    /// A paused provider turn needs the same picture. An ordinary step
    /// gets a marker only for an input actually sent on the preceding step.
    func cursor(for frame: LiveScreenFrame, continuation: Bool) -> LiveMacCursor? {
        guard !closed, frame.source.display == display, let work, work.followsDisplay,
              work.liveTurn?.computer === self, (try? work.validate()) != nil,
              let click = continuation ? presentedClick : work.lastClick,
              let mac = work.store.ports.mac, mac.available(), mac.front() == click.app,
              work.macSubject == click.app, mac.displayBounds(display) == click.bounds else { return nil }
        return .init(point: click.pointer.point, bounds: click.bounds)
    }

    /// Only record a frame that became part of the outbound model request.
    func present(_ frame: LiveScreenFrame, continuation: Bool = false) {
        guard !closed, frame.source.display == display else { return }
        let prior = shown
        shown = frame
        // Reserve one visual action on the exact window being presented.
        // The AX header lookup overlaps inference. No tree scan or second
        // provider request is needed before clicking a clear visual target.
        guard let work else { return }
        if !continuation { presentedClick = work.lastClick }
        guard let (app, bounds) = bindWindow(for: work) else { return }
        if let obstacle = work.obstacle, let prior,
           obstacle.app != app || obstacle.bounds != bounds ||
           (frame.time > obstacle.since && obstacle.pointer.changed(near: prior, latest: frame, bounds: bounds)) {
            work.obstacle = nil
        }
        // Only evidence around this exact click counts. A thumbnail can
        // miss a checkbox and mistake an unrelated animation for success.
        if let click = work.lastClick, click.app == app, click.bounds == bounds,
           !click.needsInspection, let prior, click.changed(from: prior, to: frame) {
            work.macNeedsObservation = false
            work.macReminded = false
            work.observingNavigationIn = nil
        }
        work.lastClick = nil
    }

    /// Nil when the app, the display or a permission rules out an action.
    @discardableResult
    private func bindWindow(for work: AgentWorkTurn) -> (AgentMacAccess.App, CGRect)? {
        work.pointerBinding?.cancel()
        work.pointerBinding = nil
        guard work.liveTurn?.computer === self, work.allowActions,
              (try? work.validate()) != nil, let mac = work.store.ports.mac,
              let bind = mac.bindPointer, mac.available(),
              let app = work.macSubject, app == mac.front(), app.pid != getpid(),
              !AgentMacAccess.sensitive(app.bundle) else { return nil }
        let bounds = mac.displayBounds(display)
        guard !bounds.isEmpty, !bounds.isInfinite else { return nil }
        work.pointerBinding = Task { [editorShare] in
            try Task.checkCancellation()
            if await LiveEditorAccess.shared.begin(editorShare, app: app) {
                // Allow the renderer to publish its tree during model inference.
                try await Task.sleep(for: .milliseconds(120))
            }
            try Task.checkCancellation()
            return try await bind(app, bounds)
        }
        return (app, bounds)
    }

    /// Labels and values originate in another app. Return hints only as
    /// untrusted tool data, never as part of the system instructions.
    var references: [AppControlValue] { recent.map { .object($0) } }

    init(display: CGDirectDisplayID) { self.display = display }

    func remember(_ window: AgentMacAccess.Window) {
        guard !closed else { return }
        for control in window.controls {
            guard let text = control.text, !text.isEmpty, text.utf8.count <= 8192,
                  !control.truncated, values[control.id] == nil else { continue }
            values[control.id] = text
            order.append(control.id)
            let hint = String((control.label.isEmpty ? text : control.label).prefix(64))
            recent.append(["from_id": .string(control.id), "label": .string(hint), "app": .string(window.app.name)])
        }
        if recent.count > 24 { recent.removeFirst(recent.count - 24) }
        while order.count > 256 { values.removeValue(forKey: order.removeFirst()) }
    }

    func keep(_ page: AgentMacAccess.Page) {
        if !closed, !page.text.isEmpty { self.page = page }
    }

    func text(_ id: String) throws -> String {
        guard !closed, let value = values[id] else {
            throw AgentWorkError.issue("missing_value", "That text was not read in this share or was shortened. Read the original field again.")
        }
        return value
    }

    func close() {
        closed = true
        cursorPanel?.hide()
        cursorPanel = nil
        presentedClick = nil
        work?.lastClick = nil
        work?.obstacle = nil
        awaitsWindow = false
        work?.pointerBinding?.cancel()
        work?.pointerBinding = nil
        work = nil
        Task { [editorShare] in await LiveEditorAccess.shared.end(editorShare) }
        shown = nil
        page = nil
        task = LiveMacTask()
        recent.removeAll()
        values.removeAll()
        order.removeAll()
    }
}
