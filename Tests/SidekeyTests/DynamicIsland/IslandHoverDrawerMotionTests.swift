import AppKit
import Carbon.HIToolbox
import CryptoKit
import SwiftUI
import XCTest
@testable import Sidekey

/// Inactive Edge commands cannot leave the old grid or its targets mounted.
@MainActor
final class IslandHoverDrawerMotionTests: XCTestCase {
    private final class Harness: ObservableObject {
        @Published var panelMode: IslandHoverPanelMode = .controls
        @Published var fading = false
    }

    private struct Drawer: View {
        @ObservedObject var harness: Harness
        @ObservedObject var store: HoverLayoutStore
        let bridge: IslandHoverHitBridge
        let deps: Deps
        var width: CGFloat = 312
        var hostHeight: CGFloat = 640
        var body: some View {
            // Give a retiring command room so zero height cannot hide stray controls.
            let height = max(145, IslandView.hoverPanelHeight(for: harness.panelMode)
                             - IslandDropModeControl.detachedPanelGap)
            VStack(spacing: 0) {
                IslandDropModeHoverPanel(
                    panelWidth: width, mode: .fast, selectedLanguage: nil, targetLanguage: nil,
                    panelMode: $harness.panelMode,
                    hoverHitBridge: bridge,
                    onVocabularyFocusChange: { _ in },
                    hoverStore: store, hotkeys: deps.hotkeys,
                    vocabularyViewModel: deps.vocab, fillerViewModel: deps.filler, caseViewModel: deps.caseVM,
                    onOpenHistory: { .clipboard },
                    historyCards: { _ in [] }, savedDropRequest: .constant(nil), savedDropCards: { _ in [] },
                    onSelectHistoryMode: { _ in }, onCopyHistoryCards: { _ in },
                    onHistoryPreviewAnchorChange: { _, _ in }, onPasteHistoryCards: { _ in },
                    historyPasteTargetName: { nil },
                    onSelectLanguage: { _ in }, onSelectOutputLanguage: { _ in }
                )
                .frame(width: width, height: height)
                .modifier(GlassIfWanted())
                .opacity(harness.fading ? 0 : 1)
                Spacer(minLength: 0)
            }
            .frame(width: width, height: hostHeight, alignment: .top)
            .coordinateSpace(name: IslandView.hoverZoneSpace)
            .background(Color(white: 0.32))
            .environment(\.colorScheme, .dark)
        }
    }

    private struct GlassIfWanted: ViewModifier {
        func body(content: Content) -> some View {
            if ProcessInfo.processInfo.environment["WHYTAP_HOVER_MOTION_NO_GLASS"] != nil {
                content.background(Color(white: 0.15))
            } else {
                content.islandHoverGlassSurface()
            }
        }
    }

    private struct Deps {
        let hotkeys: HotkeyPreferences
        let vocab: IslandVocabularyViewModel
        let filler: IslandFillerViewModel
        let caseVM: CaseViewModel
    }

    private struct MemoryVault: CaseVaultStoring {
        func load(using key: SymmetricKey) throws -> CaseVaultPayload { CaseVaultPayload() }
        func save(_ payload: CaseVaultPayload, using key: SymmetricKey) throws {}
        func reset() throws {}
    }

    private struct Keys: CaseVaultKeyProviding {
        func readOrCreateKey() throws -> SymmetricKey { SymmetricKey(size: .bits256) }
    }

    private final class NoAuth: CaseAuthenticating {
        func authenticate(reason: String) async throws {}
    }

    private var suiteName = ""
    override func tearDown() async throws {
        if !suiteName.isEmpty { UserDefaults().removePersistentDomain(forName: suiteName) }
    }

    private func pump(_ host: NSView, seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 120))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
    }

    func testEdgeControlsNeverMountTheToolCatalog() throws {
        suiteName = "IslandEdgeDrawer.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = HoverLayoutStore(defaults: defaults)
        store.replaceEditableSlots(with: [.dropMode, .clipboard, .notes, .calendar, .meetingRecord, .caseVault,
                                          .notifs, .outputLang, .monitor, .tasks, .subtitles])
        let deps = Deps(hotkeys: HotkeyPreferences(defaults: defaults),
                        vocab: IslandVocabularyViewModel(vocabulary: VocabularyCache(defaults: defaults)),
                        filler: IslandFillerViewModel(store: FillerTermsStore(defaults: defaults)),
                        caseVM: CaseViewModel(service: CaseVaultService(store: MemoryVault(), keyProvider: Keys()),
                                              authenticator: NoAuth()))
        let bridge = IslandHoverHitBridge()
        bridge.setEnabled(true)
        bridge.monitorsHotkeyEvents = false
        let harness = Harness()
        let drawer = Drawer(harness: harness, store: store, bridge: bridge, deps: deps)
        let host = NSHostingView(rootView: drawer.environment(\.islandEdgeStyle, true))
        let window = NSPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 312, height: 640),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            bridge.setEnabled(false)
            window.contentView = nil
            window.close()
        }

        func hasSearchField(_ view: NSView) -> Bool {
            view is IslandHoverSearchNativeField || view.subviews.contains { hasSearchField($0) }
        }
        func assertNoCatalog(for duration: TimeInterval, line: UInt = #line) {
            let end = Date().addingTimeInterval(duration)
            repeat {
                pump(host, seconds: 0.005)
                XCTAssertFalse(hasSearchField(host), line: line)
                for surface in [IslandHoverHitTargetID.Surface.tile, .result, .moreTools, .moreToggle] {
                    XCTAssertNil(bridge.regionFrame(surface, in: window), "\(surface)", line: line)
                }
                XCTAssertNil(bridge.targetFrame(.moreToolsToggle, in: window), line: line)
                XCTAssertNil(bridge.targetFrame(.init(surface: .tile, tool: .notes), in: window), line: line)
                XCTAssertNil(bridge.targetFrame(.init(surface: .moreTools, tool: .quit), in: window), line: line)
            } while Date() < end
        }

        assertNoCatalog(for: 0.25)
        harness.panelMode = .edgeShortcuts
        pump(host, seconds: 0.2)
        XCTAssertNotNil(bridge.targetFrame(.finishEdgeSelection, in: window))
        // Dismissal resets the mode while the outgoing drawer can still be mounted.
        withAnimation(.linear(duration: 0.18)) {
            harness.fading = true
            harness.panelMode = .controls
        }
        assertNoCatalog(for: 0.25)
        XCTAssertFalse(window.isVisible || window.isKeyWindow)
    }
}
