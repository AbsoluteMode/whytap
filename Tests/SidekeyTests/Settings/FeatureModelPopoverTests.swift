import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class FeatureModelPopoverTests: XCTestCase {
    func testSelectionWaitsForNativeCloseAndLeavesSettingsInPlace() async throws {
        let picker = FeatureModelPopover()
        let host = NSHostingView(rootView: ScrollView {
            Color.clear.frame(height: 80)
            Button("Model") {}.frame(width: 240, height: 30)
                .background(FeatureModelPopover.Anchor(picker: picker).allowsHitTesting(false))
        })
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 680, height: 510),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { picker.popover?.close(); window.orderOut(nil); window.close() }
        host.layoutSubtreeIfNeeded()
        let frame = window.frame
        let section = PickerSection(account: .openRouter, title: "OpenRouter", options: [
            PickerOption(model: "test/model", state: .verified, isSelected: false, hint: nil)
        ], refreshFailed: false)
        var applied: [String] = []
        func open() throws -> NSPopover {
            picker.toggle {
                ModelPicker(sections: [section], missingProviderHint: nil, onSelect: { _, model in
                    picker.dismiss {
                        XCTAssertNil(picker.popover)
                        XCTAssertTrue(window.isVisible)
                        XCTAssertTrue(window.contentView === host)
                        XCTAssertEqual(window.frame, frame)
                        applied.append(model)
                    }
                }, onRefresh: {}, onAddKey: {}, onClose: {})
            }
            return try XCTUnwrap(picker.popover)
        }

        let first = try open()
        XCTAssertTrue(first.isShown)
        XCTAssertEqual(first.behavior, .transient)
        XCTAssertFalse(first.animates)
        XCTAssertEqual(first.positioningRect.height, 30, accuracy: 1)
        XCTAssertEqual(first.positioningRect.width, 240, accuracy: 1)
        XCTAssertEqual(first.contentSize.width, 440, accuracy: 1)
        let content = try XCTUnwrap(first.contentViewController as? NSHostingController<ModelPicker>)
        content.rootView.onSelect(.openRouter, "test/model")
        picker.dismiss { XCTFail("Duplicate selection") }
        XCTAssertTrue(applied.isEmpty, "Do not update Settings inside the native close transaction")
        await nextTurn()
        XCTAssertFalse(first.isShown)
        XCTAssertEqual(applied, ["test/model"])

        let second = try open()
        picker.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: first))
        XCTAssertTrue(picker.popover === second)
        second.performClose(nil)
        await nextTurn()
        XCTAssertNil(picker.popover)
        XCTAssertEqual(applied, ["test/model"], "An outside dismissal must not replay the last pick")
    }

    func testFeatureMenuReturnSavesOnlyTheChosenRoute() async throws {
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        try keys.save("fake", account: BYOKKeyStore.account(for: .elevenLabs))
        let fixture = try await FeaturesFixture(.freshInstall, keys: keys)
        defer { fixture.cleanUp() }
        var selections = 0
        let menu = ModelMenu(viewModel: fixture.models, feature: .dropSmart, label: "Choose a model",
                             onAddKey: { XCTFail("Unexpected navigation") }, onSelected: { selections += 1 }, width: 270)
        let host = NSHostingView(rootView: menu.frame(width: 340, height: 80))
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 340, height: 80),
                              styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.orderOut(nil); window.close() }
        XCTAssertTrue(OnScreenWindowGuard.orderInBeyondEveryDisplay(window))
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        var shown: NSPopover?
        let observation = NotificationCenter.default.publisher(for: NSPopover.didShowNotification)
            .compactMap { $0.object as? NSPopover }
            .filter { $0.delegate is FeatureModelPopover }
            .sink { shown = $0 }
        defer { observation.cancel(); shown?.close() }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 170, y: 40), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            await nextTurn()
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while shown == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let popover = try XCTUnwrap(shown)
        func search(in view: NSView) -> NSSearchField? {
            (view as? NSSearchField) ?? view.subviews.lazy.compactMap { search(in: $0) }.first
        }
        let field = try XCTUnwrap(search(in: XCTUnwrap(popover.contentViewController?.view)))
        let coordinator = try XCTUnwrap(field.delegate as? ModelSearchField.Coordinator)
        while coordinator.parent.resultAnnouncement == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(fixture.routing.route(for: .dropSmart))
        XCTAssertTrue(coordinator.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertNil(fixture.routing.route(for: .dropSmart))
        while selections == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(popover.isShown)
        XCTAssertEqual(selections, 1)
        XCTAssertEqual(fixture.routing.route(for: .dropSmart),
                       FeatureRoute(account: .elevenLabs, model: ModelRegistry.elevenLabsRealtimeModel))
        XCTAssertNil(fixture.routing.route(for: .dropFast))
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.contentView === host)
    }

    private func nextTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
