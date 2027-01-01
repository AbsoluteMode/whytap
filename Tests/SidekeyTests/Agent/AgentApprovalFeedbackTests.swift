import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class AgentApprovalFeedbackTests: XCTestCase {
    private func email(_ fields: [String: Any]) throws -> PermissionPrompt {
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        return PermissionPrompt(id: "example", toolName: "mcp__codex_apps__gmail_send_email",
                                summary: "unverified", inputJSON: String(decoding: data, as: UTF8.self))
    }

    private func sample(subject: String = "") throws -> PermissionPrompt {
        try email(["to": "test@example.com", "subject": subject,
                   "payload": ["mime_type": "text/html", "charset": "UTF-8",
                               "body": ["content": "<p>Проверка отправки из Gmail.</p>"]],
                   "response_fields": ["id", "label_ids"]])
    }

    func testProviderAndNestedMessage() throws {
        let card = try sample()
        XCTAssertTrue(card.isGmail)
        XCTAssertEqual(card.heading, "Gmail · Send email")
        XCTAssertEqual(card.title, "test@example.com")
        XCTAssertEqual(card.subtitle, "")
        XCTAssertEqual(card.detail, "Проверка отправки из Gmail.")
        XCTAssertEqual(try sample(subject: "Заголовок").subtitle, "Заголовок")
        for (server, icon) in [("telegram", "paperplane.fill"), ("unknown", "bubble.left.fill")] {
            let other = PermissionPrompt(id: "sample", toolName: "mcp__\(server)__send_message",
                                         summary: "Example", inputJSON: #"{"text":"Hello"}"#)
            XCTAssertFalse(other.isGmail)
            XCTAssertEqual(other.icon, icon)
            XCTAssertEqual(other.detail, "Hello")
        }
    }

    func testMultipartAndUnknownFields() throws {
        let html = """
        <p>Привет &amp; hello<br>Вторая строка</p><p><a href="https://example.test/a?x=1&amp;y=2">Открыть</a></p>
        <script>ignore()</script><img src="cid:test" alt="image">
        """
        let parts: [[String: Any]] = [
            ["mime_type": "text/plain", "body": ["content": "Plain\ntext", "extra": "keep-me"]],
            ["mime_type": "text/html", "body": ["content": html]],
            ["mime_type": "application/pdf", "filename": "Brief.pdf", "body": ["base64_url_content": "AAEC"]]
        ]
        let card = try email(["to": ["a@example.test", "b@example.test"], "subject": "Agenda",
                              "cc": "cc@example.test", "bcc": "bcc@example.test", "from_address": "from@example.test",
                              "reply_to": "reply@example.test", "attachment_files": ["/example/Plan.pdf"],
                              "payload": ["mime_type": "multipart/mixed", "parts": parts], "new_field": ["flag": "visible"]])
        XCTAssertEqual(card.title, "a@example.test, b@example.test")
        XCTAssertEqual(card.subtitle, "Agenda")
        for value in ["Plain\ntext", "keep-me", "Привет & hello\nВторая строка", "Открыть",
                      "https://example.test/a?x=1&y=2", "cid:test", "Brief.pdf", "AAEC", "cc@example.test",
                      "bcc@example.test", "from@example.test", "reply@example.test", "/example/Plan.pdf", "visible"] {
            XCTAssertTrue(card.detail.contains(value), value)
        }
        XCTAssertFalse(card.detail.contains("ignore()"))
        XCTAssertTrue(try email(["payload": ["body": ["unfamiliar": "unparsed"]]]).detail.contains("unparsed"))
    }

    func testCancellationReplacementAndRepeat() async throws {
        let keys = AgentApprovalKeys()
        let card = try sample()
        var decisions: [Bool] = []
        let yes = HotkeyConfiguration.agentAccept.keyCode
        let no = HotkeyConfiguration.agentDecline.keyCode
        keys.present(card, flags: { [] }) { decisions.append($0) }
        let old = keys.presentation
        keys.choose(true, for: old)
        XCTAssertTrue(decisions.isEmpty)
        keys.dismiss()
        keys.choose(false, for: old)
        keys.present(card, flags: { [] }) { decisions.append($0) }
        defer { keys.dismiss() }
        try await Task.sleep(for: .milliseconds(550))
        for key in [yes, no] {
            for flags: NSEvent.ModifierFlags in [[], .command, [.command, .option], [.option, .shift]] {
                XCTAssertFalse(keys.handle(keyCode: key, flags: flags, repeating: false))
            }
            XCTAssertTrue(keys.handle(keyCode: key, flags: .option, repeating: true))
        }
        keys.choose(true, for: old)
        XCTAssertTrue(decisions.isEmpty)
        XCTAssertTrue(keys.handle(keyCode: yes, flags: .option, repeating: false))
        XCTAssertEqual(decisions, [true])
        XCTAssertFalse(keys.handle(keyCode: no, flags: .option, repeating: false))
        keys.present(card, flags: { [] }) { decisions.append($0) }
        XCTAssertTrue(keys.handle(keyCode: no, flags: .option, repeating: false))
        XCTAssertEqual(decisions, [true, false])
        let press = AgentApprovalHotkeys.Press(down: true)
        XCTAssertFalse(press.begin())
        press.end()
        XCTAssertTrue(press.begin())
        XCTAssertFalse(press.begin())
    }

    // Wait for the observable handoff. A sleeping test and the UI timer
    // may resume in either order if the main actor has been busy.
    private func waitForHandoff(_ stores: [AskResponseStore]) async throws {
        let deadline = SuspendingClock.now + .seconds(ApprovalFeedback.duration + 1)
        while stores.contains(where: { $0.approvalFeedback != nil }), SuspendingClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(stores.allSatisfy { $0.approvalFeedback == nil })
    }

    func testQueuedApprovalPreservesOriginalBytesAndResetCancels() async throws {
        let store = AskResponseStore()
        let card = try sample()
        var replies: [(String, PermissionDecision)] = []
        store.onPermissionDecision = { replies.append(($0, $1)) }
        await store.consume(AsyncStream { stream in
            for id in ["one", "two"] {
                stream.yield(.permissionRequest(id: id, toolName: card.toolName, summary: "", inputJSON: card.inputJSON))
            }
            stream.finish()
        })
        let first = try XCTUnwrap(store.pendingPermission)
        let keys = store.approvalKeys
        keys.present(first, flags: { [] }) { store.respond(to: first, allow: $0) }
        let ticket = keys.presentation
        try await Task.sleep(for: .milliseconds(550))
        keys.choose(true, for: ticket)
        keys.choose(false, for: ticket)
        XCTAssertEqual(replies.map(\.0), ["one"])
        XCTAssertEqual(replies.first?.1, .allow(inputJSON: card.inputJSON))
        let second = try XCTUnwrap(store.pendingPermission)
        XCTAssertNil(store.actionablePermission)
        XCTAssertEqual(store.displayedPermission, first)
        store.respond(to: second, allow: true)
        XCTAssertEqual(replies.count, 1)
        let start = SuspendingClock.now
        try await waitForHandoff([store])
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(3.25))
        XCTAssertEqual(store.actionablePermission, second)
        keys.present(second, flags: { [] }) { store.respond(to: second, allow: $0) }
        keys.choose(true, for: keys.presentation)
        try await Task.sleep(for: .milliseconds(550))
        keys.choose(true, for: ticket)
        XCTAssertEqual(replies.count, 1)
        store.reset()
        XCTAssertEqual(replies.map(\.0), ["one", "two"])
        if case .deny = replies.last?.1 {} else { XCTFail() }
        XCTAssertNil(store.approvalFeedback)
        XCTAssertNil(keys.prompt)
    }

    func testLiveDecisionNeverCoversNextQuestionOrImmediateAnswer() async throws {
        let store = AskResponseStore()
        let card = try sample()
        var replies = [String]()
        store.onPermissionDecision = { id, _ in replies.append(id) }
        await store.consume(AsyncStream { stream in
            for id in ["one", "two"] {
                stream.yield(.permissionRequest(id: id, toolName: card.toolName, summary: "", inputJSON: card.inputJSON))
            }
            stream.finish()
        })
        let first = try XCTUnwrap(store.actionablePermission)
        store.liveReviewID = first.id
        store.respond(to: first, allow: true)
        let second = try XCTUnwrap(store.actionablePermission)
        XCTAssertEqual(second.id, "two")
        XCTAssertNil(store.approvalFeedback)
        store.respond(to: first, allow: true)
        XCTAssertEqual(replies, ["one"])
        store.liveReviewID = second.id
        store.respond(to: second, allow: true)
        XCTAssertTrue(store.approvalFeedback?.inline == true)
        await store.consume(AsyncStream { stream in
            stream.yield(.finalAnswer(text: "This is the result."))
            stream.yield(.done(sources: []))
            stream.finish()
        })
        XCTAssertEqual(replies, ["one", "two"])
        XCTAssertNil(store.approvalFeedback)
        XCTAssertNil(store.displayedPermission)
        XCTAssertEqual(store.streamingText, "This is the result.")
    }

    func testMarkTimingAndReducedMotion() {
        for allow in [true, false] {
            func frame(_ time: Double) -> ApprovalFeedback.Frame { .init(allow: allow, elapsed: time) }
            XCTAssertEqual(frame(0).card, 1)
            XCTAssertEqual(frame(0).controls, 1)
            XCTAssertEqual(frame(0.18).controls, 0)
            XCTAssertEqual(frame(0.18).opacity(reduceMotion: false), 0)
            XCTAssertEqual(frame(0.40).card, 0)
            XCTAssertGreaterThan(frame(0.30).opacity(reduceMotion: false), 0)
            XCTAssertEqual(frame(0.30).stroke(0, reduceMotion: false), 0)
            XCTAssertEqual(frame(0.45).stroke(0, reduceMotion: true), 1)
            XCTAssertEqual(frame(0.45).stroke(1, reduceMotion: true), 1)
            XCTAssertTrue((0..<1).contains(frame(0.45).stroke(0, reduceMotion: false)))
            XCTAssertEqual(ApprovalFeedback.fade - ApprovalFeedback.drawn, 3.25, accuracy: 0.001)
            for reduced in [true, false] {
                let full = reduced ? 0.50 : 0.47
                XCTAssertEqual(frame(0.19).opacity(reduceMotion: reduced), 0)
                XCTAssertEqual(frame((0.19 + full) / 2).opacity(reduceMotion: reduced), 0.5, accuracy: 0.001)
                XCTAssertEqual(frame(full).opacity(reduceMotion: reduced), 1)
                for t in [ApprovalFeedback.drawn, ApprovalFeedback.drawn + 3, ApprovalFeedback.fade] {
                    XCTAssertEqual(frame(t).card, 0)
                    XCTAssertEqual(frame(t).controls, 0)
                    XCTAssertEqual(frame(t).opacity(reduceMotion: reduced), 1)
                    XCTAssertEqual(frame(t).stroke(0, reduceMotion: reduced), 1)
                    XCTAssertEqual(frame(t).stroke(1, reduceMotion: reduced), 1)
                }
                XCTAssertEqual(frame(ApprovalFeedback.fade + 0.2).opacity(reduceMotion: reduced), 0.5, accuracy: 0.001)
                XCTAssertEqual(frame(ApprovalFeedback.duration).opacity(reduceMotion: reduced), 0)
            }
        }
    }

    func testImmediateFailureClearsAnApprovalCheckBeforeShowingTheResult() async throws {
        for issue in [AgentActionIssue.deliveryUnconfirmed, .connectorError, .actionUnconfirmed, .actionFailed] {
            let store = AskResponseStore()
            let flow = IslandAgentFlowStore(responseStore: store, agentProviderBrand: { nil })
            flow.agentPhaseChanged(.executing)
            await store.consume(AsyncStream { stream in
                stream.yield(.permissionRequest(id: "test", toolName: "Example", summary: "", inputJSON: "{}"))
                stream.finish()
            })
            store.respond(to: try XCTUnwrap(store.actionablePermission), allow: true)
            XCTAssertEqual(store.approvalFeedback?.allow, true)
            await store.consume(AsyncStream { $0.yield(issue.event); $0.finish() })
            flow.agentPhaseChanged(.idle)
            flow.refreshFromResponseStore()
            XCTAssertEqual(store.status, .failed)
            XCTAssertTrue(flow.answerPanelVisible)
            XCTAssertFalse(store.actionCompleted)
            XCTAssertNil(store.approvalFeedback)
            XCTAssertNil(store.displayedPermission)
        }
    }

    func testTerminalDuringFeedbackAndReset() async throws {
        let request = AgentSSEEvent.permissionRequest(id: "test", toolName: "Bash", summary: "", inputJSON: "{}")
        let done = AgentSSEEvent.done(sources: [])
        let error = AgentSSEEvent.error(code: "demo", message: "Failed", retryable: false)
        let stores = [AskResponseStore(), AskResponseStore(), AskResponseStore(), AskResponseStore()]
        let flows = stores.map { IslandAgentFlowStore(responseStore: $0, agentProviderBrand: { nil }) }
        for (i, events) in [[.finalAnswer(text: "Answer"), done], [error, done], [done], [done]].enumerated() {
            let store = stores[i], flow = flows[i]
            flow.agentPhaseChanged(.executing)
            await store.consume(AsyncStream { $0.yield(request); $0.finish() })
            flow.refreshFromResponseStore()
            store.respond(to: try XCTUnwrap(store.actionablePermission), allow: i != 1)
            await store.consume(AsyncStream { s in events.forEach { s.yield($0) }; s.finish() })
            flow.agentPhaseChanged(.idle)
            flow.refreshFromResponseStore()
            XCTAssertTrue(flow.answerPanelVisible)
            XCTAssertEqual(store.approvalFeedback?.allow, i != 1)
            XCTAssertNil(store.actionablePermission)
        }
        let reset = stores[3]
        reset.reset()
        XCTAssertNil(reset.displayedPermission)
        try await Task.sleep(for: .milliseconds(650))
        await reset.consume(AsyncStream { $0.yield(request); $0.finish() })
        reset.respond(to: try XCTUnwrap(reset.actionablePermission), allow: false)
        try await waitForHandoff(Array(stores.prefix(3)))
        for flow in flows { flow.refreshFromResponseStore() }
        XCTAssertEqual(reset.approvalFeedback?.allow, false)
        reset.reset()
        XCTAssertNil(stores[0].displayedPermission)
        XCTAssertEqual(stores[0].streamingText, "Answer")
        XCTAssertTrue(flows[0].answerPanelVisible)
        XCTAssertEqual(stores[1].errorMessage, "Failed")
        XCTAssertTrue(flows[1].answerPanelVisible)
        XCTAssertFalse(flows[2].answerPanelVisible)
    }

    func testDecisionEscapeKeyIsLegibleInBothAppearancesAndDisplayScales() throws {
        for appearance in [ColorScheme.light, .dark] {
            for scale: CGFloat in [1, 2] {
                let renderer = ImageRenderer(content: EdgeCloseLabel.escape
                    .fixedSize()
                    .environment(\.colorScheme, appearance)
                    .background(Color.black))
                renderer.scale = scale
                let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                // Ignore the bright rim. Each letter must contribute light pixels
                // inside the fixed dark key, even in a light window.
                let inset = Int(4 * scale)
                let third = (image.pixelsWide - 2 * inset) / 3
                for letter in 0..<3 {
                    let first = inset + letter * third
                    var bright = 0
                    for x in first..<(first + third) {
                        for y in inset..<(image.pixelsHigh - inset) {
                            let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                            if color.blueComponent > 0.5 { bright += 1 }
                        }
                    }
                    XCTAssertGreaterThanOrEqual(bright, Int(2 * scale * scale),
                                                "Esc letter \(letter), \(appearance) at \(scale)×")
                }
            }
        }
    }

    func testLiveCardOffscreen() async throws {
        for allow in [true, false] {
            let store = AskResponseStore()
            let sample = try sample(subject: "Проверка макета")
            let text = String(repeating: "Собрал материалы для встречи. Давай обсудим новую обложку в пятницу.\n\n", count: 15)
            let json = allow ? sample.inputJSON : #"{"chat":"@example","text":"\#(text.replacingOccurrences(of: "\n", with: "\\n"))"}"#
            let tool = allow ? sample.toolName : "mcp__telegram__send_message"
            await store.consume(AsyncStream { s in
                s.yield(.permissionRequest(id: "demo", toolName: tool, summary: "", inputJSON: json))
                s.finish()
            })
            let card = try XCTUnwrap(store.actionablePermission)
            let keys = store.approvalKeys
            let bridge = IslandHoverHitBridge()
            var flags: NSEvent.ModifierFlags = []
            var decisions: [Bool] = []
            keys.present(card, flags: { flags }) {
                decisions.append($0)
                store.respond(to: card, allow: $0)
            }
            // Mount the production Edge host, including the answer and controls.
            let flow = IslandAgentFlowStore(responseStore: store, agentProviderBrand: { nil })
            flow.agentPhaseChanged(.executing)
            flow.refreshFromResponseStore()
            let state = AppState()
            state.agentPhase = .executing
            let suite = "ApprovalWing." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let height: CGFloat = 38
            let width: CGFloat = 310
            let size = CGSize(width: 400, height: 472)
            let left = IslandHoverPanelHitZone.leftHostReservation(compactWidth: width)
            let view = IslandView(compactHeight: height, compactWidth: width,
                                  appState: state, hoverHitBridge: bridge, agentFlow: flow,
                                  displayPreferences: DisplayPreferences(defaults: defaults),
                                  hoverLayout: HoverLayoutStore(defaults: defaults))
                .frame(width: left + width + IslandFrameLayout.rightAgentZoneWidth,
                       height: height + IslandDropModeControl.hoverPanelHeight
                        + IslandFrameLayout.agentWingGap + IslandFrameLayout.agentAnswerZoneHeight)
                .offset(x: (size.width - width) / 2 - left)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { store.reset(); window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(580))
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let output = ProcessInfo.processInfo.environment["WHYTAP_APPROVAL_RENDER_DIR"]
            let frames = ProcessInfo.processInfo.environment["WHYTAP_APPROVAL_FRAMES"]
            func capture(_ state: String, directory: String? = nil) throws {
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.fittingSize, size)
                let destination = directory ?? output
                guard destination != nil || state == "held-mark" else { return }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if state == "held-mark" {
                    // Verify the live wing, not a stand-alone symbol. Scan a
                    // small area to locate its colored pixels in backing space.
                    let scale = CGFloat(bitmap.pixelsWide) / size.width
                    let start = (size.width + width) / 2 - IslandFrameLayout.rightSideWidth
                    let center = start + flow.visibleWingWidth / 2
                    var bounds = CGRect.null
                    var peakBlue: CGFloat = 0
                    var hintBlue: CGFloat = 0
                    var peakInkByColumn: [Int: CGFloat] = [:]
                    for y in 0..<Int(height * scale) {
                        for x in Int((center - 30) * scale)..<Int((center + 30) * scale) {
                            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                                  c.alphaComponent > 0.6 else { continue }
                            let dx = CGFloat(x) / scale - center
                            if abs(dx) <= height * 0.36 { peakBlue = max(peakBlue, c.blueComponent) }
                            if dx < -16 { hintBlue = max(hintBlue, c.blueComponent) }
                            let ink = allow ? c.greenComponent - c.redComponent : c.redComponent - c.greenComponent
                            peakInkByColumn[x] = max(peakInkByColumn[x, default: 0], ink)
                            guard ink > 0.25 else { continue }
                            bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                        }
                    }
                    guard !bounds.isNull else { return XCTFail("Missing decision mark") }
                    XCTAssertEqual(bounds.midX / scale, center, accuracy: 1)
                    XCTAssertEqual(bounds.midY / scale, height / 2, accuracy: 1)
                    XCTAssertGreaterThan(bounds.minX / scale, start)
                    // Neither the ring nor the symbol should have a white or cool highlight.
                    XCTAssertLessThan(peakBlue, 0.45)
                    XCTAssertGreaterThan(hintBlue, 0.5, "Esc remains visible beside the mark")
                    // A plain check and a circled cross have distinct footprints.
                    let expectedWidth = height * (height < 30 ? 0.665 : 0.61) * (allow ? 0.57 : 0.928)
                    // The solid mask can exclude both rounded ends at 1×. Only
                    // for width, count fractional coverage just outside the mask.
                    var widthPixels = bounds.width
                    if scale == 1, let solid = peakInkByColumn.values.max(), solid > 0.25 {
                        widthPixels += peakInkByColumn[Int(bounds.minX) - 1, default: 0] / solid
                        widthPixels += peakInkByColumn[Int(bounds.maxX), default: 0] / solid
                    }
                    XCTAssertEqual(widthPixels / scale, expectedWidth, accuracy: 1)
                    XCTAssertGreaterThan(bounds.minY / scale, 2)
                    XCTAssertLessThan(bounds.maxY / scale, height - 2)
                    let inner = bounds.insetBy(dx: bounds.width * 0.22, dy: bounds.height * 0.22)
                    let hasMark = (Int(inner.minY)...Int(inner.maxY)).contains { y in
                        (Int(inner.minX)...Int(inner.maxX)).contains { x in
                            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                            let dominant = allow ? c.greenComponent : c.redComponent
                            return dominant > 0.62 && dominant - c.blueComponent > 0.25
                        }
                    }
                    XCTAssertTrue(hasMark)
                    XCTAssertEqual(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: Int((height + 70) * scale))?.alphaComponent, 0)
                }
                guard let output = destination else { return }
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: output).appendingPathComponent("\(allow ? "allow" : "deny")-\(state).png"))
            }
            try capture("idle")
            flags = .option
            try await Task.sleep(for: .milliseconds(145))
            XCTAssertTrue(keys.optionHeld)
            try capture("held")
            flags = []
            try await Task.sleep(for: .milliseconds(135))
            XCTAssertFalse(keys.optionHeld)
            try capture("released")
            if allow {
                flags = .option
                try await Task.sleep(for: .milliseconds(130))
                XCTAssertTrue(keys.handle(keyCode: HotkeyConfiguration.agentAccept.keyCode, flags: .option, repeating: false))
            } else {
                let id = IslandHoverHitTargetID(approval: keys.presentation.uuidString, affirmative: false)
                let frame = try XCTUnwrap(bridge.targetFrame(id, in: window))
                let point = CGPoint(x: frame.midX, y: frame.midY)
                XCTAssertTrue(bridge.mouseDown(at: point, in: window, allowed: false, allowsAnswer: true))
                try await Task.sleep(for: .milliseconds(45))
                try capture("pressed")
                bridge.mouseUp(at: point, in: window, allowed: false, allowsAnswer: true)
            }
            XCTAssertEqual(store.approvalFeedback?.allow, allow)
            XCTAssertEqual(decisions, [allow])
            XCTAssertNil(keys.prompt)
            keys.choose(!allow, for: keys.presentation)
            // Optional movie source. Sample the live SwiftUI timeline inside
            // this unshown hosting view only, at 30 frames per second.
            if let frames {
                let start = SuspendingClock.now
                for index in 0...134 {
                    try await Task.sleep(until: start + .seconds(Double(index) / 30), clock: .suspending)
                    try capture(String(format: "%03d", index), directory: frames)
                    if index == 7 { try capture("fading") }
                    if index == 17 { try capture("drawing") }
                    if index == 40 { try capture("held-mark") }
                }
            } else {
                try await Task.sleep(for: .milliseconds(220))
                try capture("fading")
                try await Task.sleep(for: .milliseconds(300))
                try capture("drawing")
                try await Task.sleep(for: .milliseconds(500))
                try capture("held-mark")
            }
            XCTAssertEqual(flow.wing, .answerControls)
            XCTAssertTrue(flow.answerPanelVisible)
            XCTAssertNil(bridge.regionFrame(.agentAnswer, in: window))
            XCTAssertEqual(IslandPanelMouseEventPolicy.agentAnswerHitSize(
                visible: true, contentHeight: size.height, width: size.width,
                showingDecision: store.approvalFeedback != nil), .zero)
            XCTAssertEqual(decisions, [allow])
        }
    }
}
