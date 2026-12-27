import AVFoundation
import XCTest
@testable import Sidekey

@MainActor
final class ScreenRecordingRemovalTests: XCTestCase {
    func testScreenRecordingIsNotRequiredForReadyState() {
        let snapshot = PermissionsHelper.Snapshot(
            accessibilityGranted: true,
            microphoneStatus: .authorized
        )

        XCTAssertTrue(
            snapshot.allRequiredGranted,
            "Screen Recording must not block launch; Sidekey no longer samples the screen for the orb palette."
        )
    }

    func testAppLaunchDoesNotStartLiveScreenCaptureForOrbLuminance() throws {
        let source = try loadSource(named: "AppDelegate.swift")

        XCTAssertFalse(source.contains("startLiveLuminanceIfPermitted()"))
        XCTAssertFalse(source.contains("enterLiveMode()"))
        XCTAssertFalse(source.contains("Screen Recording (orb adaptive palette)"))
    }

    func testFloatingDotPanelDoesNotStartScreenCaptureFromOrbPhase() throws {
        let source = try loadSource(named: "FloatingDotPanel.swift")

        XCTAssertFalse(source.contains("await luminance.start()"))
        XCTAssertFalse(source.contains("await luminance.stop()"))
    }

    func testPermissionsSurfaceOffersExplicitScreenshotAccess() throws {
        let settings = try loadSource(named: "SettingsPermissionsView.swift")

        XCTAssertTrue(settings.contains("title: \"Screen Recording\""))
        XCTAssertTrue(settings.contains("await viewModel.requestScreenRecording()"))
    }

    func testOnlyExplicitScreenshotAndSettingsEntriesMayRequestScreenRecording() throws {
        let forbidden = [
            "CGRequestScreenCaptureAccess",
            "ScreenCapture.hasPermission",
            "/usr/sbin/screencapture"
        ]
        let offenders = try appSourceFiles().compactMap { url -> String? in
            // WHY: .project-docs/decisions/2026-10-20-screenshot-toolbar.md
            // The user explicitly added screenshots; launch/orb/meetings still must not prompt.
            if url.path.hasSuffix("/Screenshots/ScreenshotCoordinator.swift") { return nil }
            // WHY: .project-docs/decisions/2026-10-22-agent-answers-and-screen.md
            // Requested agent frames use the same app-owned TCC boundary.
            if url.path.hasSuffix("/Agent/AgentScreenCapture.swift") { return nil }
            if url.lastPathComponent == "PermissionsHelper.swift" { return nil }
            guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let hits = forbidden.filter { source.contains($0) }
            guard !hits.isEmpty else { return nil }
            return "\(url.lastPathComponent): \(hits.joined(separator: ", "))"
        }

        XCTAssertTrue(
            offenders.isEmpty,
            "Only explicit Screenshot or Settings actions may request Screen Recording: \(offenders.joined(separator: "; "))"
        )
    }

    func testLiveShareUsesOneFilteredDisplayAndOnlyVideo() throws {
        let files = try appSourceFiles()
        let stream = try XCTUnwrap(files.first { $0.path.hasSuffix("/Agent/Live/LiveDisplayStream.swift") })
        let source = try String(contentsOf: stream, encoding: .utf8)
        XCTAssertEqual(source.components(separatedBy: ".startCapture(").count - 1, 1)
        XCTAssertEqual(source.components(separatedBy: ".addStreamOutput(").count - 1, 1)
        XCTAssertTrue(source.contains("type: .screen"))
        XCTAssertTrue(source.contains("config.capturesAudio = false"))
        XCTAssertTrue(source.contains("config.captureMicrophone = false"))
        XCTAssertTrue(source.contains("processID == getpid()"))
        XCTAssertTrue(source.contains("excludingApplications: [own], exceptingWindows: []"))
        XCTAssertFalse(source.contains("SCScreenshotManager"))
        XCTAssertFalse(source.contains("SCRecordingOutput"))
        XCTAssertFalse(source.contains("type: .audio"))
        XCTAssertFalse(source.contains("type: .microphone"))
        XCTAssertTrue(source.contains(".stopCapture"))
    }

    func testOnlyExplicitCaptureAndSettingsPermissionEntriesMayUseScreenCaptureKit() throws {
        // WHY: .project-docs/decisions/2026-12-26-agent-live.md
        // Only the explicitly opened Live share may stream a display.
        let displayPaths = Set(candidateSourceRoots().map {
            $0.appendingPathComponent("Sources/Sidekey/Agent/Live/LiveDisplayStream.swift").standardizedFileURL.path
        })
        let forbidden = [
            "import ScreenCaptureKit",
            "SCStream",
            "SCShareableContent",
            "SCStreamOutput",
            "SCStreamConfiguration"
        ]
        // WHY: .project-docs/decisions/2026-12-26-agent-objects.md
        // The Shot workspace can take one explicit still. It must never start a stream.
        let files = try appSourceFiles()
        let paths = Set(candidateSourceRoots().map {
            $0.appendingPathComponent("Sources/Sidekey/Agent/Workspace/AgentShotCapture.swift").standardizedFileURL.path
        })
        let shot = try XCTUnwrap(files.first { paths.contains($0.standardizedFileURL.path) })
        let capture = try String(contentsOf: shot, encoding: .utf8)
        XCTAssertEqual(capture.components(separatedBy: "SCScreenshotManager.captureImage(").count - 1, 1)
        XCTAssertTrue(capture.contains("ScreenshotCaptureConfiguration.protectedCaseWindowIDs(in: windows)"))
        XCTAssertTrue(capture.contains("let ids = excluded(in: NSApp.windows)"))
        XCTAssertTrue(capture.contains("excludingWindows: content.windows.filter { ids.contains($0.windowID) }"))
        XCTAssertFalse(capture.contains(".startCapture("))

        let offenders = files.compactMap { url -> String? in
            if url.path.hasSuffix("/Screenshots/ScreenshotCoordinator.swift") { return nil }
            if url.path.hasSuffix("/Agent/AgentScreenCapture.swift") { return nil }
            if displayPaths.contains(url.standardizedFileURL.path) { return nil }
            if url.lastPathComponent == "PermissionsHelper.swift" { return nil }
            guard let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let hits = forbidden.filter { token in
                if url == shot && (token == "import ScreenCaptureKit" || token == "SCShareableContent") {
                    return false
                }
                return source.contains(token)
            }
            guard !hits.isEmpty else { return nil }
            return "\(url.lastPathComponent): \(hits.joined(separator: ", "))"
        }

        XCTAssertTrue(
            offenders.isEmpty,
            "Meeting audio must not rely on ScreenCaptureKit/SCStream: \(offenders.joined(separator: "; "))"
        )
    }

    func testSettingsPermissionRequestDoesNotCaptureImagesOrStartStreams() throws {
        let source = try loadSource(named: "PermissionsHelper.swift")
        XCTAssertFalse(source.contains("SCScreenshotManager"))
        XCTAssertFalse(source.contains("SCStream("))
        XCTAssertFalse(source.contains(".startCapture("))
    }

    func testScreenshotEntryUsesStillImagesAndDoesNotStartARecordingStream() throws {
        let file = try XCTUnwrap(try appSourceFiles().first { $0.path.hasSuffix("/Screenshots/ScreenshotCoordinator.swift") })
        let source = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(source.contains("SCScreenshotManager.captureImage("))
        XCTAssertTrue(source.contains("func start(fullDisplay:"))
        XCTAssertTrue(source.contains("extension ScreenshotScrollCrop"))
        XCTAssertTrue(source.contains("config.sourceRect = capturePoints"))
        XCTAssertFalse(source.contains("SCStream("))
        XCTAssertFalse(source.contains(".startCapture("))
        XCTAssertFalse(source.contains("SCStreamOutput"))
    }

    func testAgentScreenToolUsesStillImagesOnlyAfterInvocation() throws {
        let file = try XCTUnwrap(try appSourceFiles().first { $0.path.hasSuffix("/Agent/AgentScreenCapture.swift") })
        let source = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(source.contains("SCScreenshotManager.captureImage("))
        XCTAssertTrue(source.contains("func handle("))
        XCTAssertTrue(source.contains("guard permission()"))
        XCTAssertFalse(source.contains("SCStream("))
        XCTAssertFalse(source.contains(".startCapture("))
        XCTAssertFalse(source.contains("SCStreamOutput"))
    }

    func testWorkspaceShotRequiresPermissionBeforeFetchingOneRequestedFrame() async throws {
        let source = try AgentFixture.screen()
        let requested = expectation(description: "Injected permission request")
        var granted = false
        var displays: [CGDirectDisplayID?] = []
        let access = ScreenRecordingAccess(isGranted: { granted }, request: { requested.fulfill() })
        let camera = AgentShotCapture(permission: ScreenshotPermissionGate(access: access), fetch: { display in
            displays.append(display)
            return source
        })
        XCTAssertFalse(access.requested)
        XCTAssertTrue(displays.isEmpty)
        do {
            _ = try await camera.take(source.display)
            XCTFail("A denied request cannot return a frame")
        } catch AgentWorkError.issue(let code, _) {
            XCTAssertEqual(code, "screen_permission")
        }
        await fulfillment(of: [requested], timeout: 2)
        XCTAssertTrue(displays.isEmpty)
        granted = true
        let frame = try await camera.take(source.display)
        XCTAssertEqual(displays, [source.display])
        XCTAssertTrue(frame.image === source.image)
    }

    private func loadSource(named filename: String) throws -> String {
        let candidates = candidateSourceURLs(for: filename)
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let source = String(data: data, encoding: .utf8) {
                return source
            }
        }
        throw XCTSkip("Source file \(filename) not reachable from test bundle.")
    }

    private func candidateSourceURLs(for filename: String) -> [URL] {
        let env = ProcessInfo.processInfo.environment
        var roots: [URL] = []
        if let srcroot = env["SRCROOT"] { roots.append(URL(fileURLWithPath: srcroot)) }
        if let pkgRoot = env["PACKAGE_PATH"] { roots.append(URL(fileURLWithPath: pkgRoot)) }

        let thisFile = URL(fileURLWithPath: #filePath)
        var cursor = thisFile.deletingLastPathComponent()
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: cursor.appendingPathComponent("Package.swift").path) {
                roots.append(cursor)
                break
            }
            cursor.deleteLastPathComponent()
        }

        return roots.flatMap { root in
            [
                root.appendingPathComponent("Sources").appendingPathComponent("Sidekey").appendingPathComponent(filename),
                root.appendingPathComponent("Sources").appendingPathComponent("Sidekey").appendingPathComponent("Settings").appendingPathComponent(filename),
                root.appendingPathComponent("Sources").appendingPathComponent("Sidekey").appendingPathComponent("WindowChrome").appendingPathComponent(filename)
            ]
        }
    }

    private func appSourceFiles() throws -> [URL] {
        let roots = candidateSourceRoots()
        let manager = FileManager.default
        for root in roots {
            let sourceRoot = root.appendingPathComponent("Sources").appendingPathComponent("Sidekey")
            guard manager.fileExists(atPath: sourceRoot.path) else { continue }
            let enumerator = manager.enumerator(
                at: sourceRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            let urls = (enumerator?.compactMap { $0 as? URL } ?? []).filter { url in
                url.pathExtension == "swift"
            }
            if !urls.isEmpty { return urls }
        }
        throw XCTSkip("Sidekey source root not reachable from test bundle.")
    }

    private func candidateSourceRoots() -> [URL] {
        let env = ProcessInfo.processInfo.environment
        var roots: [URL] = []
        if let srcroot = env["SRCROOT"] { roots.append(URL(fileURLWithPath: srcroot)) }
        if let pkgRoot = env["PACKAGE_PATH"] { roots.append(URL(fileURLWithPath: pkgRoot)) }

        let thisFile = URL(fileURLWithPath: #filePath)
        var cursor = thisFile.deletingLastPathComponent()
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: cursor.appendingPathComponent("Package.swift").path) {
                roots.append(cursor)
                break
            }
            cursor.deleteLastPathComponent()
        }
        return roots
    }
}
