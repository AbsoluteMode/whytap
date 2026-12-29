import AppKit
import ScreenCaptureKit
import XCTest
@testable import Sidekey

@MainActor
final class LocalLiveDisplay: LiveDisplayStreaming {
    let display: CGDirectDisplayID = 730
    var selected: CGDirectDisplayID? = 730
    var route = AgentRunOptions(model: "fixture", openCodeProvider: .openAI)
    var secure = false
    var allowed = true
    var starts = 0
    var stops = 0
    var settings = 0
    var controlGranted = true
    var controlSettings = 0
    var held = false
    var pending: CheckedContinuation<Void, Never>?
    var sink: AsyncThrowingStream<LiveScreenFrame, Error>.Continuation?

    func frames(on id: CGDirectDisplayID) async throws -> AsyncThrowingStream<LiveScreenFrame, Error> {
        XCTAssertEqual(id, display)
        starts += 1
        let (frames, sink) = AsyncThrowingStream<LiveScreenFrame, Error>.makeStream()
        self.sink = sink
        if held { await withCheckedContinuation { pending = $0 } }
        return frames
    }

    func stop() { stops += 1; sink?.finish() }

    func screen(timeout: Duration = .seconds(3), access: ScreenshotPermissionGate? = nil) -> LiveScreen {
        let value = LiveScreen(makeStream: { _ in self }, permission: access ?? .granted,
                               openSettings: { self.settings += 1 }, display: { self.selected },
                               secure: { self.secure }, allowed: { self.allowed },
                               canControl: { self.controlGranted }, openControlSettings: { self.controlSettings += 1 },
                               timeout: timeout)
        value.route = { .init(self.route) }
        return value
    }

    func frame(_ gray: CGFloat) throws -> LiveScreenFrame {
        let bitmap = try XCTUnwrap(AgentShotRenderer.bitmap(160, 94))
        bitmap.setFillColor(gray: gray, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 160, height: 94))
        return LiveScreenFrame(source: .init(image: try XCTUnwrap(bitmap.makeImage()), display: display, scale: 1))
    }

    func send(_ value: LiveScreenFrame) async {
        sink?.yield(value)
        for _ in 0..<4 { await Task.yield() }
    }

    func start(_ session: AgentLiveSession, first: LiveScreenFrame) async {
        session.toggleScreen()
        for _ in 0..<100 where sink == nil { await Task.yield() }
        await send(first)
        for _ in 0..<100 where session.screen.state != .sharing { await Task.yield() }
        XCTAssertEqual(session.screen.state, .sharing)
    }
}

@MainActor
final class LiveScreenTests: XCTestCase {
    private func wait(_ check: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<400 {
            if check() { return }
            try? await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("Timed out waiting for the local stream", file: file, line: line)
    }

    func testVideoConfigurationNeverCapturesSystemOrMicAudio() {
        for size in [CGSize(width: 3024, height: 1964), CGSize(width: 900, height: 2020), CGSize(width: 512, height: 334)] {
            let config = LiveDisplayStream.configuration(points: size, pixelScale: 2)
            XCTAssertEqual(max(config.width, config.height), min(1920, Int(max(size.width, size.height) * 2)))
            XCTAssertEqual(Double(config.width) / Double(config.height), size.width / size.height, accuracy: 0.002)
            XCTAssertEqual(config.queueDepth, 3)
            XCTAssertEqual(config.minimumFrameInterval.seconds, 1.0 / 6.0, accuracy: 0.0001)
            let control = LiveDisplayStream.configuration(points: size, pixelScale: 2, usingMac: true)
            XCTAssertEqual(control.minimumFrameInterval.seconds, 0.1, accuracy: 0.0001)
            XCTAssertFalse(control.capturesAudio)
            XCTAssertEqual(control.width, config.width)
            XCTAssertEqual(control.height, config.height)
            XCTAssertTrue(config.showsCursor)
            XCTAssertFalse(control.showsCursor)
            XCTAssertFalse(config.capturesAudio)
            if #available(macOS 15.0, *) { XCTAssertFalse(config.captureMicrophone) }
        }
    }

    func testFrameComparisonHandlesSmallDisplaysAndRowPadding() throws {
        func frame(width: Int, height: Int, color: UInt32, padding: UInt8) throws -> LiveScreenFrame {
            var value: CVPixelBuffer?
            let attributes = [kCVPixelBufferBytesPerRowAlignmentKey: 64] as CFDictionary
            XCTAssertEqual(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &value), kCVReturnSuccess)
            let buffer = try XCTUnwrap(value)
            do {
                XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
                defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                XCTAssertGreaterThan(stride, width * 4)
                for y in 0..<height {
                    let row = base.advanced(by: y * stride)
                    memset(row, Int32(padding), stride)
                    for x in 0..<width { row.storeBytes(of: color, toByteOffset: x * 4, as: UInt32.self) }
                }
            }
            let image = try XCTUnwrap(LiveDisplayStream.Receiver.copyImage(buffer))
            return LiveScreenFrame(source: .init(image: image, display: 24, scale: 1))
        }
        for (width, height) in [(1, 1), (111, 83), (117, 1920)] {
            let black = try frame(width: width, height: height, color: 0xff000000, padding: 0)
            let same = try frame(width: width, height: height, color: 0xff000000, padding: 255)
            let white = try frame(width: width, height: height, color: 0xffffffff, padding: 0)
            XCTAssertFalse(black.differs(from: same))
            XCTAssertTrue(white.differs(from: black))
        }
    }

    func testScreenBufferIsOwnedIdleIsNotAFrameAndBlankRevokes() async throws {
        var pixelBuffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 96, 54, kCVPixelFormatType_32BGRA, nil, &pixelBuffer), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixelBuffer)
        func color(_ white: Bool) throws {
            XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            for row in 0..<54 {
                let address = base.advanced(by: row * CVPixelBufferGetBytesPerRow(buffer))
                for i in 0..<96 { address.storeBytes(of: white ? UInt32.max : UInt32(0xff000000), toByteOffset: i * 4, as: UInt32.self) }
            }
        }
        let (frames, sink) = AsyncThrowingStream<LiveScreenFrame, Error>.makeStream()
        let receiver = LiveDisplayStream.Receiver(display: 24, scale: 1, sink: sink)
        var iterator = frames.makeAsyncIterator()
        receiver.receive(.started, buffer: nil, secure: false)
        try color(false)
        // Exercise the same dictionary bridge as the ScreenCaptureKit delegate.
        var description: CMVideoFormatDescription?
        XCTAssertEqual(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer,
                                                                   formatDescriptionOut: &description), noErr)
        var time = CMSampleTimingInfo(duration: .init(value: 1, timescale: 6),
                                      presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        let format = try XCTUnwrap(description)
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer,
                                                               formatDescription: format, sampleTiming: &time,
                                                               sampleBufferOut: &sample), noErr)
        let ready = try XCTUnwrap(sample)
        let attachments = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(ready, createIfNecessary: true))
        let metadata = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        let key = SCStreamFrameInfo.status.rawValue as NSString
        let value = NSNumber(value: SCFrameStatus.complete.rawValue)
        CFDictionarySetValue(metadata, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(value).toOpaque())
        receiver.receive(ready, secure: false)
        receiver.receive(.idle, buffer: nil, secure: false)
        try color(true)
        receiver.receive(.complete, buffer: buffer, secure: false)
        receiver.receive(.blank, buffer: nil, secure: false)
        let first = try await iterator.next()
        let second = try await iterator.next()
        let a = try XCTUnwrap(first), b = try XCTUnwrap(second)
        XCTAssertEqual(a.source.display, 24)
        XCTAssertTrue(b.differs(from: a))
        let fresh = LiveScreenFrame(source: a.source)
        XCTAssertFalse(fresh.differs(from: a), "Reusing a pool buffer must not alter a frame already received")
        do { _ = try await iterator.next(); XCTFail("Expected the stream to close") }
        catch LiveDisplayStream.Failure.unavailable { }
    }

    func testSharingIsExplicitPermissionRequestsDoNotLeakFramesOrDoublePrompt() async throws {
        let feed = LocalLiveDisplay()
        var asks = 0, now = Date()
        let access = ScreenRecordingAccess(isGranted: { false }, request: { asks += 1 }, now: { now })
        let mic = LiveFixtures()
        let live = mic.session(screen: feed.screen(access: .init(access: access)))
        defer { live.stop() }
        live.toggleScreen()
        live.start()
        await wait { live.phase == .listening }
        XCTAssertEqual(live.screen.state, .off)
        live.toggleScreen()
        live.toggleScreen()
        await wait { asks == 1 }
        XCTAssertEqual(live.screen.state, .permission)
        XCTAssertEqual(feed.starts, 0)
        XCTAssertEqual(feed.settings, 0)
        now = now.addingTimeInterval(2)
        live.toggleScreen()
        XCTAssertEqual(feed.settings, 1)
        XCTAssertEqual(asks, 1)
        live.beginTyping()
        live.endTyping("Привет")
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        XCTAssertNil(try token.screenForRequest(route: .init(feed.route)))
        XCTAssertThrowsError(try token.source(display: nil, moment: .current))
        XCTAssertEqual(feed.starts, 0)
    }

    func testOnlyCurrentShareCanAttachToAnOpenConversation() async throws {
        let feed = LocalLiveDisplay(), mic = LiveFixtures()
        let live = mic.session(screen: feed.screen())
        defer { live.stop() }
        live.start()
        await wait { live.phase == .listening }
        mic.begin()
        mic.end()
        await wait { live.job != nil }
        let job = try XCTUnwrap(live.job)
        let old = try XCTUnwrap(AgentLiveTurn(live, job: job))
        await feed.start(live, first: try feed.frame(0))
        XCTAssertTrue(old.current)
        XCTAssertNil(try old.screenForRequest(route: .init(feed.route)))
        XCTAssertThrowsError(try old.source(display: nil, moment: .current))
        live.complete(job)
        live.beginTyping()
        live.endTyping("Что видно?")
        let new = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        XCTAssertTrue(new.typed)
        XCTAssertEqual(old.conversation, new.conversation)
        XCTAssertNotNil(try new.screenForRequest(route: .init(feed.route)))
        XCTAssertThrowsError(try new.source(display: 99, moment: .command))
        live.toggleScreen()
        XCTAssertEqual(mic.cancelled, [new.id])
        XCTAssertFalse(new.current)
        XCTAssertEqual(live.screen.state, .off)
        XCTAssertEqual(feed.stops, 1)
        XCTAssertThrowsError(try new.checkDelivery(route: .init(feed.route)))
        XCTAssertTrue(live.active)
    }

    func testVoiceKeepsDisappearingMenuAndRefreshesAfterToolWithoutRecapturing() async throws {
        let feed = LocalLiveDisplay(), mic = LiveFixtures()
        let live = mic.session(screen: feed.screen())
        defer { live.stop() }
        live.start()
        await wait { live.phase == .listening }
        let background = try feed.frame(0.05)
        await feed.start(live, first: background)
        mic.begin()
        await wait { live.phase == .hearing }
        let menu = try feed.frame(0.9)
        await feed.send(menu)
        let closed = try feed.frame(0.05)
        await feed.send(closed)
        mic.end()
        await wait { live.job != nil }
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        let command = try XCTUnwrap(token.screenForRequest(route: .init(feed.route)))
        XCTAssertTrue(try token.source(display: nil, moment: .earlier).image === menu.source.image)
        XCTAssertEqual(command.command.map(\.time), [menu.time, closed.time])
        XCTAssertNil(command.update)
        let after = try feed.frame(0.5)
        await feed.send(after)
        let latest = try XCTUnwrap(token.screenForRequest(route: .init(feed.route)))
        XCTAssertEqual(latest.update?.time, after.time)
        XCTAssertTrue(try token.source(display: nil, moment: .command).image === closed.source.image)
        XCTAssertTrue(try token.source(display: nil, moment: .current).image === after.source.image)
        let smallChange = try feed.frame(0.051)
        XCTAssertFalse(smallChange.differs(from: closed))
        await feed.send(smallChange)
        let updated = try token.screenForRequest(route: .init(feed.route))
        XCTAssertEqual(updated?.update?.time, smallChange.time)
        let objects = AgentWorkspace(ports: .init(capture: { _ in XCTFail("No separate capture"); return background.source }))
        var options = feed.route
        options.liveTurn = token
        let work = try AgentFixture.begin(objects, options: options)
        _ = try await work.shot(.shotCapture, [:])
        XCTAssertTrue(objects.shots.first?.source.image === closed.source.image)
        XCTAssertEqual(feed.starts, 1)
    }

    func testReadOnlyScreenToolCannotFallBackToAnUnsharedDisplayOrUseAnEarlierShare() async throws {
        var captures = 0
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        let live = mic.session(screen: feed.screen())
        defer { live.stop() }
        live.start()
        await wait { live.phase == .listening }
        let call = NativeAgentToolCall(id: "capture", name: "capture_screen", arguments: [:])
        var tools = NativeAgentTools(directory: FileManager.default.temporaryDirectory, allowActions: false)
        tools.capture = { _ in captures += 1; return .success(.object([:])) }
        for enabled in [false, true] {
            if enabled { await feed.start(live, first: try feed.frame(0.3)) }
            live.beginTyping()
            live.endTyping("Посмотри")
            let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            tools.liveTurn = token
            let result = await tools.execute(call)
            XCTAssertEqual(result.image != nil, enabled)
            if !enabled { XCTAssertTrue(result.text.contains("screen_off")) }
            live.complete(token.id)
            let stale = await tools.execute(call)
            XCTAssertNil(stale.image)
        }
        XCTAssertEqual(captures, 0)
    }

    func testTypedCommandWhileScreenStartsWaitsForFrameAndRejectsRouteMismatch() async throws {
        let mic = LiveFixtures(), feed = LocalLiveDisplay()
        let live = mic.session(screen: feed.screen())
        defer { live.stop() }
        live.start()
        await wait { live.phase == .listening }
        live.toggleScreen()
        await wait { feed.sink != nil }
        live.beginTyping()
        live.endTyping("Что на экране?")
        let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
        var options = feed.route
        options.liveTurn = token
        XCTAssertNotNil(token.share)
        let first = try feed.frame(0.8)
        let delivery = Task { @MainActor in
            try await LiveScreenRequest.make(messages: [["role": "user", "content": "Request"]],
                                             promptIndex: 0, options: options, continuation: false)
        }
        await Task.yield()
        await feed.send(first)
        let body = try await delivery.value
        XCTAssertEqual((body.first?["content"] as? [[String: Any]])?.last?["type"] as? String, "input_image")
        XCTAssertThrowsError(try token.checkDelivery(route: LiveScreen.Route(.init(model: "other"))))
        XCTAssertEqual(live.screen.state, .changed)
        XCTAssertEqual(mic.cancelled, [token.id])
    }

    func testDisplayModelPermissionAndSecureInputCannotCarryOverPixelsToAnotherRequest() async throws {
        for cause in ["display", "permission", "secure", "route", "pin", "transport", "lock"] {
            let mic = LiveFixtures(), feed = LocalLiveDisplay()
            let live = mic.session(screen: feed.screen())
            let center = NotificationCenter()
            live.observeLock(center)
            defer { live.stop() }
            live.start()
            await wait { live.phase == .listening }
            await feed.start(live, first: try feed.frame(0.7))
            live.beginTyping()
            live.endTyping("Посмотри")
            let job = try XCTUnwrap(live.job)
            let token = try XCTUnwrap(AgentLiveTurn(live, job: job))
            live.review(true)
            switch cause {
            case "display": feed.selected = 177
            case "permission": feed.allowed = false
            case "secure": feed.secure = true
            case "route": feed.route.model = "new"
            case "pin": feed.route.openRouterProvider = "new"
            case "transport": feed.sink?.finish(throwing: LiveDisplayStream.Failure.unavailable)
            default: center.post(name: .init("com.apple.screenIsLocked"), object: nil)
            }
            live.screen.recheck()
            await wait { !live.screen.state.engaged }
            XCTAssertFalse(token.current, cause)
            XCTAssertThrowsError(try token.checkDelivery(route: .init(feed.route)))
            XCTAssertEqual(mic.cancelled, [job], cause)
            XCTAssertEqual(feed.stops, 1)
            XCTAssertEqual(live.active, cause != "lock")
            if cause == "lock" { XCTAssertNil(mic.output) }
        }
    }

    func testAStoppedOrTimedOutStartCannotReopenOrReplaceASecondShare() async throws {
        for timeout in [false, true] {
            let feed = LocalLiveDisplay(), mic = LiveFixtures()
            feed.held = true
            let live = mic.session(screen: feed.screen(timeout: timeout ? .milliseconds(100) : .seconds(3)))
            defer { live.stop() }
            live.start()
            live.toggleScreen()
            await wait { feed.pending != nil }
            let old = try XCTUnwrap(feed.pending)
            let oldSink = try XCTUnwrap(feed.sink)
            if timeout { await wait { live.screen.state == .unavailable } } else { live.toggleScreen() }
            XCTAssertEqual(feed.stops, 1)
            old.resume()
            oldSink.yield(try feed.frame(1))
            await wait { feed.stops == 2 }
            XCTAssertFalse(live.screen.state.engaged)
            feed.held = false
            feed.sink = nil
            let fresh = try feed.frame(0.75)
            await feed.start(live, first: fresh)
            live.beginTyping()
            live.endTyping("Что видно?")
            let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            XCTAssertTrue(try token.source(display: nil, moment: .command).image === fresh.source.image)
        }
    }

    func testOnlyByteIdenticalUpdatesShareAnImageAndTheNewestFrameStillBinds() async throws {
        for provider in [OpenCodeModelProvider.openAI, .anthropic, .openRouter] {
            let mic = LiveFixtures(), feed = LocalLiveDisplay()
            feed.route.openCodeProvider = provider
            let live = mic.session(screen: feed.screen())
            defer { live.stop() }
            live.start(usingMac: true)
            await wait { feed.sink != nil }
            let first = try feed.frame(0.4)
            await feed.send(first)
            await wait { live.phase == .listening && live.screen.state == .sharing }
            mic.begin()
            mic.end()
            await wait { live.job != nil }
            let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            var options = feed.route
            options.liveTurn = token
            func makeRequest() async throws -> String {
                let messages = try await LiveScreenRequest.make(messages: [["role":"user", "content":"Сравни"]],
                    promptIndex: 0, options: options, continuation: false)
                return String(decoding: try JSONSerialization.data(withJSONObject: messages,
                    options: [.withoutEscapingSlashes]), as: UTF8.self)
            }
            let same = try feed.frame(0.4)
            await feed.send(same)
            let wire = try await makeRequest()
            let jpeg = try await AgentShotOutput.jpeg(first.source.image)
            XCTAssertEqual(wire.components(separatedBy: jpeg).count, 2)
            XCTAssertTrue(wire.contains("current screen matches"))
            XCTAssertEqual(token.computer?.shown?.time, same.time)
            let changed = try feed.frame(0.44)
            XCTAssertFalse(changed.differs(from: first), "The coarse scroll threshold would miss this difference")
            await feed.send(changed)
            let distinct = try await makeRequest()
            let next = try await AgentShotOutput.jpeg(changed.source.image)
            XCTAssertNotEqual(jpeg, next)
            XCTAssertTrue(distinct.contains(jpeg) && distinct.contains(next))
            XCTAssertFalse(distinct.contains("current screen matches"))
            XCTAssertEqual(token.computer?.shown?.time, changed.time)
        }
    }

    func testProviderRequestsUseBoundedOrderedImagesAndDoNotAccumulateOrPersistFrames() async throws {
        for provider in [OpenCodeModelProvider.openAI, .anthropic, .openRouter] {
            let mic = LiveFixtures(), feed = LocalLiveDisplay()
            feed.route.openCodeProvider = provider
            let live = mic.session(screen: feed.screen())
            live.start()
            await wait { live.phase == .listening }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubURLProtocol.self]
            let session = URLSession(configuration: config)
            StubURLProtocol.reset()
            defer { live.stop(); session.invalidateAndCancel(); StubURLProtocol.reset() }
            let responses: [String: Any]
            if provider == .openAI {
                responses = ["status": "completed", "output": [["type": "message", "content": [["type": "output_text", "text": "done"]]]]]
            } else if provider == .anthropic {
                responses = ["stop_reason": "end_turn", "content": [["type": "text", "text": "done"]]]
            } else {
                responses = ["choices": [["message": ["role": "assistant", "content": "done"], "finish_reason": "stop"]]]
            }
            let canned = try JSONSerialization.data(withJSONObject: responses)
            StubURLProtocol.handler = { _ in (200, ["Content-Type": "application/json"], canned) }
            let first = try feed.frame(0.1)
            await feed.start(live, first: first)
            live.beginTyping()
            for i in 1...30 { await feed.send(try feed.frame(CGFloat(i) / 50)) }
            let last = try feed.frame(0.75)
            await feed.send(last)
            XCTAssertTrue(StubURLProtocol.capturedRequests.isEmpty)
            live.endTyping("Сравни")
            let token = try XCTUnwrap(AgentLiveTurn(live, job: XCTUnwrap(live.job)))
            var options = feed.route
            options.liveTurn = token
            var model = NativeAgentModel(options: options, key: "fixture", system: options.liveInstructions,
                                         history: [.init(user: "prior", assistant: "previous answer")], prompt: "Сравни",
                                         http: .init(session: session), usageSink: { _ in }, diagnosticsSink: { _ in })
            let firstJPEG = try await AgentShotOutput.jpeg(first.source.image)
            let lastJPEG = try await AgentShotOutput.jpeg(last.source.image)
            let next = try feed.frame(0.94)
            let updateJPEG = try await AgentShotOutput.jpeg(next.source.image)
            for step in 0..<2 {
                if step != 0 { await feed.send(next) }
                _ = try await model.next(tools: [])
                XCTAssertEqual(StubURLProtocol.capturedRequests.count, step + 1)
                let bytes = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                let key = provider == .openAI ? "input" : "messages"
                let messages = try XCTUnwrap(object[key] as? [[String: Any]])
                let firstIndex = provider == .openRouter ? 1 : 0
                XCTAssertEqual(messages[firstIndex]["content"] as? String, "prior")
                let current = try XCTUnwrap(messages[firstIndex + 2]["content"] as? [[String: Any]])
                XCTAssertEqual(current.first?["text"] as? String, "Сравни")
                let blocks = messages.flatMap { $0["content"] as? [[String: Any]] ?? [] }
                let images = blocks.compactMap { item -> String? in
                    if provider == .anthropic {
                        return (item["source"] as? [String: String])?["data"]
                    }
                    if provider == .openAI { return item["image_url"] as? String }
                    return (item["image_url"] as? [String: String])?["url"]
                }
                let prefix = provider == .anthropic ? "" : "data:image/jpeg;base64,"
                let expected = [firstJPEG, lastJPEG] + (step == 0 ? [] : [updateJPEG])
                XCTAssertEqual(images.count, expected.count)
                XCTAssertTrue(images == expected.map { prefix + $0 }, "Images are in chronological order")
                XCTAssertEqual(model.messages[2]["content"] as? String, "Сравни")
                let retained = String(decoding: try JSONSerialization.data(withJSONObject: model.messages), as: UTF8.self)
                XCTAssertFalse(retained.contains("jpeg"))
                XCTAssertFalse(retained.contains(String(firstJPEG.prefix(28))))
            }
            // A spoken addition becomes the new image-bearing user turn.
            // Prior text stays in the model history without its JPEGs.
            let direction = "Вставь сумму в это поле"
            model.appendDirection(direction)
            _ = try await model.next(tools: [])
            let data = try XCTUnwrap(StubURLProtocol.capturedBodies.last)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let messages = try XCTUnwrap(body[provider == .openAI ? "input" : "messages"] as? [[String: Any]])
            let blocks = messages.compactMap { $0["content"] as? [[String: Any]] }
            let follow = try XCTUnwrap(blocks.first { $0.first?["text"] as? String == "User continued while you were working:\n" + direction })
            XCTAssertEqual(follow.filter { ["image", "input_image", "image_url"].contains($0["type"] as? String ?? "") }.count, 3)
            XCTAssertTrue(messages.contains { $0["content"] as? String == "Сравни" })
            XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: model.messages), as: UTF8.self).contains("jpeg"))
            live.toggleScreen()
            do { _ = try await model.next(tools: []); XCTFail("Revoked provider request") }
            catch is CancellationError { }
            XCTAssertEqual(StubURLProtocol.capturedRequests.count, 3)
        }
    }
}
