import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class IslandCompanionLayoutTests: XCTestCase {
    private func display(width: CGFloat, height: CGFloat) -> IslandScreenDescriptor {
        let desktop = CGRect(x: -21000, y: -22000, width: width, height: height)
        return IslandScreenDescriptor(uuid: "fixture", frame: desktop,
            visibleFrame: CGRect(x: desktop.minX, y: desktop.minY + 54, width: width, height: height - 78),
            safeAreaTopInset: 0, auxiliaryTopLeftArea: nil, auxiliaryTopRightArea: nil)
    }

    func testDisplayAndPlacementChangesPublishHostBeforeCompanionObservers() throws {
        let center = NotificationCenter()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let edge = EdgeFanPreferences(defaults: defaults, center: center)
        let host = IslandScreenResolver.repositionHostNotification
        let display = IslandScreenCache.didRefreshNotification
        let selection = IslandScreenResolver.selectionDidChangeNotification
        for order in [[host, display, selection], [selection, display, host]] {
            var events: [Notification.Name] = []
            let tokens = order.map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { note in
                    MainActor.assumeIsolated { events.append(note.name) }
                }
            }
            defer { tokens.forEach(center.removeObserver) }
            IslandScreenResolver.announcePlacementChange(in: center, name: display)
            let id = UUID().uuidString
            IslandScreenResolver.setPreferredDisplayUUID(id, in: defaults, center: center)
            IslandScreenResolver.setPreferredDisplayUUID(id, in: defaults, center: center)
            edge.set(edge.position == .left ? .right : .left)
            XCTAssertEqual(events, [host, display, host, selection, host, selection])
        }
    }

    func testAudioDropKeepsBothBoxesWhenOtherPanelsArrive() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: -22000, y: -22000, width: 1440, height: 900)
        var screen = IslandScreenDescriptor(uuid: "fixture", frame: frame,
            visibleFrame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - 32),
            safeAreaTopInset: 32,
            auxiliaryTopLeftArea: CGRect(x: frame.minX, y: frame.maxY - 32, width: 630, height: 32),
            auxiliaryTopRightArea: CGRect(x: frame.maxX - 630, y: frame.maxY - 32, width: 630, height: 32))
        for side in [IslandPosition.top, .left, .right, .bottom] {
            screen.edge = EdgeAnchor(side: side, fraction: 0.47)
            for meetingFirst in [true, false] {
                let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { _, _ in })
                let meeting = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
                let drop = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
                meeting.isReleasedWhenClosed = false
                drop.isReleasedWhenClosed = false
                defer { meeting.close(); drop.close() }
                var received: [MeetingFileImportMode] = []
                let view = MeetingFileDropAreaView(onDrop: { _, mode in received.append(mode); return true }, onEnd: {})
                drop.contentView = view
                for mode in MeetingFileImportMode.allCases { view.box(mode).reduceMotion = { true } }
                func addMeeting() {
                    coordinator.position(meeting, for: .meeting, size: EdgeMeetingRibbon.detected.size)
                }
                if meetingFirst { addMeeting() }
                coordinator.position(drop, for: .fileDrop, size: MeetingFileDropZone.areaSize, padding: MeetingFileDropZone.motionMargin)
                if !meetingFirst { addMeeting() }
                func check(_ point: CGPoint, _ expected: MeetingFileImportMode?, file: StaticString = #filePath, line: UInt = #line) {
                    let drag = FakeDrag(files: [URL(fileURLWithPath: "/tmp/fixture.m4a")],
                                        at: drop.convertPoint(fromScreen: point))
                    let op: NSDragOperation = expected == nil ? [] : .copy
                    received = []
                    XCTAssertEqual(view.draggingEntered(drag), op, file: file, line: line)
                    XCTAssertEqual(view.draggingUpdated(drag), op, file: file, line: line)
                    XCTAssertEqual(view.prepareForDragOperation(drag), expected != nil, file: file, line: line)
                    XCTAssertEqual(view.performDragOperation(drag), expected != nil, file: file, line: line)
                    XCTAssertEqual(received, expected.map { [$0] } ?? [], file: file, line: line)
                }
                for height: CGFloat in [0, 155, 0] {
                    let answer = screen.edge.answerFrame(CGSize(width: 310, height: height),
                        in: screen.visibleFrame, expanded: false, voice: false)
                    coordinator.follow(EdgePopupLayout(anchor: screen.edge, answerClose: height > 0,
                                                      occupied: height > 0 ? [answer] : []))
                    for mode in MeetingFileImportMode.allCases {
                        let box = drop.convertToScreen(view.box(mode).frame)
                        XCTAssertTrue(screen.visibleFrame.contains(box))
                        XCTAssertFalse(box.intersects(meeting.frame))
                        check(CGPoint(x: box.midX, y: box.midY), mode)
                    }
                    check(CGPoint(x: meeting.frame.midX, y: meeting.frame.midY), nil)
                    check(screen.edge.orbCenter(in: screen.visibleFrame), nil)
                    if height > 0 { check(CGPoint(x: answer.midX, y: answer.midY), nil) }
                }
                coordinator.remove(meeting, for: .meeting)
                let slot = EdgePopupLayout(anchor: screen.edge).place(MeetingFileDropZone.areaSize, in: screen.visibleFrame)
                let margin = MeetingFileDropZone.motionMargin
                XCTAssertEqual(drop.frame, slot.insetBy(dx: -margin, dy: -margin))
            }
        }
    }

    func testGrowingAnswerLateApprovalAndMeetingMoveExistingSwitchAndUndo() {
        _ = NSApplication.shared
        let sizes = [CGSize(width: 1440, height: 900), CGSize(width: 800, height: 1280), CGSize(width: 1280, height: 720)]
        for size in sizes {
            var screen = display(width: size.width, height: size.height)
            var placement: EdgePopupLayout?
            let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { layout, _ in placement = layout })
            let panels = (0..<3).map { _ in
                NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            }
            defer { panels.forEach { $0.orderOut(nil) } }
            let question = panels[0], approval = panels[1], meeting = panels[2]
            for side in [IslandPosition.top, .left, .right, .bottom] {
                let edge = EdgeAnchor(side: side, fraction: 0.47)
                screen.edge = edge
                coordinator.follow(EdgePopupLayout(anchor: edge))
                for isUndo in [false, true] {
                    let card = CGSize(width: 310, height: isUndo ? 45 : 98)
                    coordinator.position(question, for: .replacement, size: card)
                    let initial = question.frame
                    // The interactive question yields to Case. Saved / Undo stays visible.
                    if isUndo { coordinator.position(approval, for: .approval, size: CGSize(width: 310, height: 162)) }
                    coordinator.position(meeting, for: .meeting, size: EdgeMeetingRibbon.detected.size)
                    for height: CGFloat in [0, 155, 244, 0] {
                        let answer = edge.answerFrame(CGSize(width: 310, height: height),
                            in: screen.visibleFrame, expanded: false, voice: false)
                        coordinator.follow(EdgePopupLayout(anchor: edge, answerClose: height > 0,
                                                          occupied: height > 0 ? [answer] : []))
                        let frames = placement?.occupied ?? []
                        XCTAssertEqual(frames.count, (isUndo ? 3 : 2) + (height > 0 ? 1 : 0))
                        XCTAssertTrue(frames.contains(meeting.frame))
                        if isUndo { XCTAssertTrue(frames.contains(approval.frame)) }
                        XCTAssertEqual(frames.last, question.frame)
                        XCTAssertEqual(question.frame.size, card)
                        for (i, rect) in frames.enumerated() {
                            XCTAssertTrue(screen.visibleFrame.contains(rect))
                            XCTAssertFalse(frames.prefix(i).contains(where: rect.intersects), "\(side) \(size) \(frames)")
                        }
                    }
                    coordinator.remove(approval, for: .approval)
                    coordinator.remove(meeting, for: .meeting)
                    XCTAssertEqual(question.frame, initial)
                    coordinator.remove(question, for: .replacement)
                }
                XCTAssertFalse(panels.contains { $0.isVisible || $0.isKeyWindow })
            }
        }
    }

    func testHistoryAvoidsEnlargedNotificationOnEverySide() {
        var screen = display(width: 800, height: 1280)
        let history = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        var placement: EdgePopupLayout?
        let coordinator = EdgePopupCoordinator(screen: { screen }, publish: { layout, _ in placement = layout })
        for side in [IslandPosition.top, .left, .right, .bottom] {
            screen.edge = EdgeAnchor(side: side, fraction: 0.47)
            for width: CGFloat in [310, 536] {
                let size = CGSize(width: width, height: CaseHistoryCard.height)
                coordinator.position(history, for: .caseHistory, size: size, padding: 32)
                let panel = IslandFrameLayout.notificationPanelFrame(on: screen, companions: placement)
                XCTAssertTrue(screen.visibleFrame.contains(panel))
                XCTAssertFalse(panel.intersects(history.frame.insetBy(dx: 32, dy: 32)))
            }
        }
    }

    func testNarrowDisplaysContainNativePillAndItsHoverTarget() {
        _ = NSApplication.shared
        for width: CGFloat in [720, 800, 1024] {
            var screen = display(width: width, height: 1280)
            for side in [IslandPosition.top, .left, .right, .bottom] {
                screen.edge = EdgeAnchor(side: side, fraction: 0.47)
                let panel = IslandFrameLayout.notificationPanelFrame(on: screen)
                XCTAssertTrue(screen.visibleFrame.contains(panel))
                let insets = IslandNotificationPill.panelInsets(side: side)
                for task in [true, false] {
                    let long = String(repeating: "Example ", count: 40)
                    let event = LocalNotificationEvent(id: "long", source: "lab", sourceName: "Test",
                        title: long, body: long, link: nil, timestamp: .now)
                    let pill = IslandNotificationPill(event: event, deadline: .now, isTask: task, duration: 8, side: side)
                    let size = NSHostingView(rootView: pill.content(progress: 1, hovered: false)).fittingSize
                    XCTAssertEqual(size.width, IslandNotificationPill.pillMaxWidth, accuracy: 0.5)
                    let rect = CGRect(x: insets.leading, y: insets.top, width: size.width, height: size.height)
                    let hot = IslandNotificationPill.visualFrame(for: rect, hovered: true, reduceMotion: false, side: side)
                    XCTAssertTrue(CGRect(origin: .zero, size: panel.size).contains(hot))
                }
            }
        }
    }

    func testReplacementFitsFromFirstLayoutOnAllFourEdges() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for side in [IslandPosition.top, .bottom, .right, .left] {
            let hub = LocalNotificationHub(directory: root.appendingPathComponent(side.rawValue))
            defer { hub.setSuspended(true) }
            var screen = display(width: 800, height: 1280)
            screen.edge = EdgeAnchor(side: side, fraction: 0.47)
            let host = NotifyHostingView.make(hub: hub, side: side)
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = host
            defer { panel.contentView = nil; panel.close() }
            // The window discards the previous target in $current.willSet.
            let reset = hub.$current.sink { _ in host.clearInteractiveRect() }
            defer { reset.cancel() }
            let long = String(repeating: "Example ", count: 20)
            let cards = ["Short", long, long, "Brief"].map {
                LocalNotificationEvent(id: UUID().uuidString, source: "test", sourceName: "Test",
                    title: $0, body: $0, link: nil, timestamp: .now)
            }
            for card in cards { _ = await hub.receive(card) }
            var previous: CGRect?
            for (index, card) in cards.enumerated() {
                let width = IslandNotificationPill.fittedWidth(for: card, isTask: false)
                if card.title == long { XCTAssertEqual(width, 292) }
                let frame = IslandFrameLayout.notificationPanelFrame(on: screen, pillWidth: width)
                if index > 0 {
                    let oldID = hub.presentationID
                    hub.dismiss()
                    XCTAssertEqual(host.interactiveRect, .zero)
                    XCTAssertNotEqual(hub.presentationID, oldID)
                    hub.activatePresentation(oldID)
                }
                XCTAssertEqual(hub.current?.id, card.id)
                panel.setFrame(frame, display: false)
                host.frame = CGRect(origin: .zero, size: frame.size)
                host.layoutSubtreeIfNeeded()
                let first = host.interactiveRect
                XCTAssertTrue(host.bounds.contains(first), "\(side): \(first) in \(host.bounds)")
                XCTAssertEqual(first.width, width, accuracy: 1)
                XCTAssertEqual(first.height, IslandNotificationPill.pillHeight, accuracy: 0.5)
                if card.title == long {
                    XCTAssertEqual(first.width, 292)
                    XCTAssertEqual(first.height, 32)
                    let insets = IslandNotificationPill.panelInsets(side: side)
                    XCTAssertEqual(first.minX, insets.leading)
                    XCTAssertEqual(first.minY, host.isFlipped ? insets.top : insets.bottom)
                }
                if index == 2 { XCTAssertEqual(previous, first) }
                previous = first
                try await Task.sleep(for: .milliseconds(260))
                host.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.interactiveRect, first, "\(side) moved after initial layout")
                XCTAssertFalse(panel.isVisible)
            }
            hub.dismiss()
            XCTAssertEqual(host.interactiveRect, .zero)
        }
    }

    func testEqualWidthReplacementAcceptsFirstClickOnlyForNewHistoryItem() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for side in [IslandPosition.top, .bottom, .right, .left] {
            let hub = LocalNotificationHub(directory: root.appendingPathComponent(side.rawValue))
            defer { hub.setSuspended(true) }
            var opened = [Int64]()
            hub.openDropHistory = { opened.append($0) }
            let host = NotifyHostingView.make(hub: hub, side: side)
            let reset = hub.$current.sink { _ in host.clearInteractiveRect() }
            defer { reset.cancel() }
            var screen = display(width: 800, height: 1280)
            screen.edge = EdgeAnchor(side: side, fraction: 0.47)
            let frame = IslandFrameLayout.notificationPanelFrame(on: screen)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = host
            defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
            XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(panel))
            for id: Int64 in [31, 57] {
                let card = LocalNotificationEvent(id: UUID().uuidString, source: "builtin.drop", sourceName: "Drop",
                    title: "Saved", body: String(repeating: "Recorded example ", count: 10), link: nil,
                    timestamp: .now, dropHistoryID: id)
                XCTAssertEqual(IslandNotificationPill.fittedWidth(for: card, isTask: false), 292)
                _ = await hub.receive(card)
            }
            try await Task.sleep(for: .milliseconds(260))
            let oldID = hub.presentationID
            hub.setHovered(true)
            hub.dismiss()
            XCTAssertEqual(host.interactiveRect, .zero)
            host.layoutSubtreeIfNeeded()
            let hot = host.interactiveRect
            XCTAssertEqual(hot.width, 292, accuracy: 0.5)
            XCTAssertEqual(hub.current?.dropHistoryID, 57)
            hub.activatePresentation(oldID)
            XCTAssertTrue(opened.isEmpty)
            let center = CGPoint(x: hot.midX, y: hot.midY)
            XCTAssertNotNil(host.hitTest(center))
            XCTAssertNil(host.hitTest(CGPoint(x: hot.minX + 1, y: hot.minY + 1)))
            try await Task.sleep(for: .milliseconds(260))
            XCTAssertEqual(hot, host.interactiveRect)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: host.convert(center, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                panel.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(opened, [57])
            XCTAssertNil(hub.current)
            XCTAssertEqual(host.interactiveRect, .zero)
            XCTAssertFalse(panel.isKeyWindow)
        }
    }

    func testSettingsSyncUpdatesExistingOverlaysAndPreservesDeletedPreference() throws {
        _ = NSApplication.shared
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var changes: [Bool] = []
        let prefs = PrivacyPreferences(defaults: defaults, onSyncedProtection: { changes.append($0) })
        let panels = (0..<2).map { _ in NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                                backing: .buffered, defer: true) }
        defer { for panel in panels { panel.isReleasedWhenClosed = false; panel.close() } }
        let key = PrivacyPreferences.screenshotProtectionKey
        let items: Set<String> = [SettingsSyncItem.preference(key)]
        prefs.screenshotProtectionEnabled = false
        panels.forEach { prefs.trackScreenshotProtection(of: $0) }
        XCTAssertTrue(panels.allSatisfy { $0.sharingType == .readOnly })
        defaults.set(true, forKey: key)
        SettingsSyncLiveReload.reload(items: items, defaults: defaults)
        XCTAssertTrue(panels.allSatisfy { $0.sharingType == .none })
        defaults.removeObject(forKey: key)
        SettingsSyncLiveReload.reload(items: items, defaults: defaults)
        XCTAssertTrue(panels.allSatisfy { $0.sharingType == .readOnly })
        XCTAssertEqual(changes, [true, false])
        XCTAssertNil(defaults.object(forKey: key))
        prefs.screenshotProtectionEnabled = true
        XCTAssertTrue(panels.allSatisfy { $0.sharingType == .none })
    }

    func testSharingModeTracksExistingAndNewPanelsWithoutClosing() throws {
        _ = NSApplication.shared
        let name = "CompanionPanelTests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = PrivacyPreferences(defaults: defaults)
        let panels = (0..<2).map { _ in NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                                backing: .buffered, defer: true) }
        defer { for panel in panels { panel.isReleasedWhenClosed = false; panel.close() } }
        prefs.trackScreenshotProtection(of: panels[0])
        XCTAssertEqual(panels[0].sharingType, .readOnly)
        prefs.screenshotProtectionEnabled = true
        prefs.trackScreenshotProtection(of: panels[1])
        XCTAssertTrue(panels.allSatisfy { $0.sharingType == .none })
        prefs.screenshotProtectionEnabled = false
        XCTAssertTrue(panels.allSatisfy { $0.sharingType == .readOnly })
    }
}
