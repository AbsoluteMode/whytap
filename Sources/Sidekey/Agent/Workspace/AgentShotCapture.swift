import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

struct AgentShotSource {
    let image: CGImage
    let display: CGDirectDisplayID
    let scale: CGFloat

    var size: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }
    var bounds: CGRect { CGRect(origin: .zero, size: size) }
    var cost: Int { image.bytesPerRow * image.height }
}

/// Native-resolution pixels stay local. A question about the current
/// screen and a request for Shot share the same interactive capture.
// WHY: .project-docs/decisions/2026-12-26-agent-objects.md
@MainActor
final class AgentShotCapture {
    private let permission: ScreenshotPermissionGate
    private let timeout: Duration
    private let fetch: @MainActor (CGDirectDisplayID?) async throws -> AgentShotSource
    private var busy = false

    init(permission: ScreenshotPermissionGate? = nil,
         timeout: Duration = .seconds(10),
         fetch: @escaping @MainActor (CGDirectDisplayID?) async throws -> AgentShotSource = AgentShotCapture.frame) {
        self.permission = permission ?? ScreenshotPermissionGate()
        self.timeout = timeout
        self.fetch = fetch
    }

    func take(_ display: CGDirectDisplayID?) async throws -> AgentShotSource {
        try Task.checkCancellation()
        guard !busy else { throw AgentWorkError.busy }
        guard permission.step() == .capture else {
            throw AgentWorkError.issue("screen_permission", "Allow Whytap in System Settings → Privacy & Security → Screen & System Audio Recording, then ask again.")
        }
        busy = true
        defer { busy = false }
        let (stream, output) = AsyncThrowingStream<AgentShotSource, Error>.makeStream()
        let capture = Task { @MainActor [fetch] in
            do {
                try Task.checkCancellation()
                let result = try await fetch(display)
                try Task.checkCancellation()
                output.yield(result)
                output.finish()
            } catch {
                output.finish(throwing: (error as? AgentWorkError) ??
                    AgentWorkError.issue("capture_failed", "Could not capture the selected display. Check Screen Recording access."))
            }
        }
        let deadline = Task { @MainActor [timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            output.finish(throwing: AgentWorkError.issue("capture_timeout", "Screen capture took too long."))
            capture.cancel()
        }
        defer { output.finish(); capture.cancel(); deadline.cancel() }
        var iterator = stream.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw AgentWorkError.cancelled }
        try Task.checkCancellation()
        return result
    }

    static func excluded(in windows: [NSWindow]) -> Set<CGWindowID> {
        // Agent chrome can cover the words the user just asked us to mark.
        // Protected windows are excluded explicitly even on OS versions
        // where WindowServer ignores a panel's sharingType.
        let overlays = windows.compactMap { window -> CGWindowID? in
            guard window.isVisible, window is NSPanel || window.sharingType == .none else { return nil }
            return CGWindowID(exactly: window.windowNumber)
        }
        return ScreenshotCaptureConfiguration.protectedCaseWindowIDs(in: windows).union(overlays)
    }

    private static func frame(_ requested: CGDirectDisplayID?) async throws -> AgentShotSource {
        guard !AppState.shared.screenshotActive else { throw AgentWorkError.busy }
        let screen = NSScreen.screens.first { $0.frame == IslandScreenResolver.currentDescriptor().frame }
        let display = requested ?? (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard let target = content.displays.first(where: { $0.displayID == display }) else {
            throw AgentWorkError.issue("display_unavailable", "The selected display is unavailable.")
        }
        let ids = excluded(in: NSApp.windows)
        let filter = SCContentFilter(display: target, excludingWindows: content.windows.filter { ids.contains($0.windowID) })
        let config = ScreenshotCaptureConfiguration.make(contentRect: filter.contentRect, pointPixelScale: filter.pointPixelScale)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        guard !AppState.shared.screenshotActive else { throw AgentWorkError.busy }
        return AgentShotSource(image: image, display: display, scale: CGFloat(filter.pointPixelScale))
    }
}

enum AgentShotOutput {
    static func jpeg(_ image: CGImage) async throws -> String {
        try jpegData(image).base64EncodedString()
    }

    static func jpegData(_ image: CGImage, whiteBackground: Bool = false) throws -> Data {
        try Task.checkCancellation()
        let factor = min(1, 1920 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * factor))
        let height = max(1, Int(CGFloat(image.height) * factor))
        guard let context = AgentShotRenderer.bitmap(width, height) else { throw ScreenshotImageError.rendering }
        context.interpolationQuality = .high
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        if whiteBackground {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(frame)
        }
        context.draw(image, in: frame)
        guard let sample = context.makeImage() else { throw ScreenshotImageError.rendering }
        for quality in [0.8, 0.55, 0.3] {
            try Task.checkCancellation()
            let output = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(target, sample, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(target), output.length <= 2_000_000 {
                return output as Data
            }
        }
        throw AgentWorkError.issue("image_too_large", "Use text or crop the Shot before requesting a preview.")
    }

    static func png(_ image: CGImage, scale: CGFloat) async throws -> Data {
        try Task.checkCancellation()
        return try ScreenshotDownload.png(image, scale: scale)
    }

    @MainActor static func deliver(_ data: Data, to destination: String) async throws -> String? {
        try Task.checkCancellation()
        if destination == "copy" {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setData(data, forType: .png) else {
                throw AgentWorkError.issue("copy_failed", "Couldn’t copy the screenshot.")
            }
            return nil
        }
        guard destination == "downloads" else { throw AgentWorkError.invalid }
        return try await save(data)
    }

    private static func save(_ data: Data) async throws -> String {
        do {
            let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            try Task.checkCancellation()
            return try ScreenshotDownload.write(data, directory: folder).path
        } catch is CancellationError { throw AgentWorkError.cancelled }
        catch { throw AgentWorkError.issue("save_failed", "Couldn’t write to Downloads. Check access and free space.") }
    }
}
