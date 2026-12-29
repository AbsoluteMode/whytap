import AppKit
import Carbon.HIToolbox
import CoreMedia
import ScreenCaptureKit

// WHY: .project-docs/decisions/2026-12-26-agent-live.md
/// Own the pixels independently of ScreenCaptureKit. Keeping surfaces from
/// the capture pool across a model request would eventually stall the stream.
struct LiveScreenFrame {
    let source: AgentShotSource
    let time: ContinuousClock.Instant
    private let thumbnail: Data

    init(source: AgentShotSource, time: ContinuousClock.Instant = .now) {
        self.source = source
        self.time = time
        // Sample the stream's BGRA pixels directly. Drawing a second full
        // desktop image to downscale it adds a large transient allocation.
        let image = source.image
        let width = image.width, height = image.height, stride = image.bytesPerRow
        guard width > 0, height > 0, width <= 1920, height <= 1920,
              image.bitsPerPixel == 32, stride >= width * 4,
              let data = image.dataProvider?.data, CFDataGetLength(data) / stride >= height,
              let raw = CFDataGetBytePtr(data) else {
            thumbnail = Data()
            return
        }
        defer { withExtendedLifetime(data) {} }
        let columns = 96, rows = 54
        var samples = Data(count: columns * rows * 4)
        samples.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            for y in 0..<rows {
                let rowIndex = (y * 2 + 1) * height / (2 * rows)
                let row = UnsafeRawPointer(raw.advanced(by: rowIndex * stride))
                for x in 0..<columns {
                    let column = (x * 2 + 1) * width / (2 * columns)
                    let pixel = row.loadUnaligned(fromByteOffset: column * 4, as: UInt32.self)
                    output.storeBytes(of: pixel, toByteOffset: (y * columns + x) * 4, as: UInt32.self)
                }
            }
        }
        thumbnail = samples
    }

    /// The latest frame is always used, even for a tiny edit. This comparison
    /// only decides whether the older view also deserves space in the prompt.
    func differs(from other: Self) -> Bool {
        guard time != other.time else { return false }
        guard !thumbnail.isEmpty, other.thumbnail.count == thumbnail.count else { return true }
        var changed = 0
        for (a, b) in zip(thumbnail, other.thumbnail) where abs(Int(a) - Int(b)) > 14 {
            changed += 1
            if changed >= 32 { return true }
        }
        return false
    }
}

@MainActor
protocol LiveDisplayStreaming: AnyObject {
    func frames(on display: CGDirectDisplayID) async throws -> AsyncThrowingStream<LiveScreenFrame, Error>
    func stop()
}

@MainActor
final class LiveDisplayStream: LiveDisplayStreaming {
    enum Failure: Error { case unavailable, secureInput }
    private let usingMac: Bool
    init(usingMac: Bool = false) { self.usingMac = usingMac }

    private var stream: SCStream?
    private var receiver: Receiver?
    private var closed = false

    static func selectedDisplay() -> CGDirectDisplayID? {
        let frame = IslandScreenResolver.currentDescriptor().frame
        return NSScreen.screens.first { $0.frame == frame }?
            .deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")].flatMap { ($0 as? NSNumber)?.uint32Value }
    }

    static func configuration(points: CGSize, pixelScale: CGFloat, usingMac: Bool = false) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = min(pixelScale, 1920 / max(1, max(points.width, points.height)))
        config.width = max(1, Int((points.width * scale).rounded()))
        config.height = max(1, Int((points.height * scale).rounded()))
        config.minimumFrameInterval = CMTime(value: 1, timescale: usingMac ? 10 : 6)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        // Manual sharing includes the user's pointer. A Computer Use
        // frame has its own marker and compares the unobscured target.
        config.showsCursor = !usingMac
        config.scalesToFit = true
        config.queueDepth = 3
        config.capturesAudio = false
        if #available(macOS 15.0, *) { config.captureMicrophone = false }
        return config
    }

    func frames(on display: CGDirectDisplayID) async throws -> AsyncThrowingStream<LiveScreenFrame, Error> {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        try Task.checkCancellation()
        // Exclude the *application*, not a one-off list of visible windows.
        // This covers new Agent, Shot, Case and approval panels too.
        guard !closed, let target = content.displays.first(where: { $0.displayID == display }),
              let own = content.applications.first(where: { $0.processID == getpid() }) else { throw Failure.unavailable }
        let filter = SCContentFilter(display: target, excludingApplications: [own], exceptingWindows: [])
        let points = filter.contentRect.size
        guard points.width > 0, points.height > 0 else { throw Failure.unavailable }
        let config = Self.configuration(points: points, pixelScale: CGFloat(filter.pointPixelScale), usingMac: usingMac)
        let (frames, sink) = AsyncThrowingStream<LiveScreenFrame, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let receiver = Receiver(display: display, scale: CGFloat(config.width) / points.width, sink: sink)
        let stream = SCStream(filter: filter, configuration: config, delegate: receiver)
        self.receiver = receiver
        self.stream = stream
        let queue = DispatchQueue(label: "Agent.Live.screen", qos: .userInitiated, autoreleaseFrequency: .workItem)
        try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        guard !closed, !Task.isCancelled else {
            // Stop might have run while ScreenCaptureKit was starting.
            try? await stream.stopCapture()
            throw CancellationError()
        }
        return frames
    }

    func stop() {
        closed = true
        receiver?.sink.finish()
        if let stream {
            if let receiver { try? stream.removeStreamOutput(receiver, type: .screen) }
            stream.stopCapture { _ in }
        }
        stream = nil
        receiver = nil
    }

    final class Receiver: NSObject, SCStreamOutput, SCStreamDelegate {
        let display: CGDirectDisplayID
        let scale: CGFloat
        let sink: AsyncThrowingStream<LiveScreenFrame, Error>.Continuation

        init(display: CGDirectDisplayID, scale: CGFloat, sink: AsyncThrowingStream<LiveScreenFrame, Error>.Continuation) {
            self.display = display
            self.scale = scale
            self.sink = sink
        }

        func stream(_ stream: SCStream, didStopWithError error: Error) {
            sink.finish(throwing: Failure.unavailable)
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen else { return }
            receive(sampleBuffer, secure: IsSecureEventInputEnabled())
        }

        func receive(_ sampleBuffer: CMSampleBuffer, secure: Bool) {
            guard sampleBuffer.isValid, let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else {
                sink.finish(throwing: Failure.unavailable)
                return
            }
            receive(status, buffer: sampleBuffer.imageBuffer, secure: secure)
        }

        func receive(_ status: SCFrameStatus, buffer: CVPixelBuffer?, secure: Bool) {
            guard !secure else { sink.finish(throwing: Failure.secureInput); return }
            switch status {
            case .idle, .started: return
            case .complete: break
            default: sink.finish(throwing: Failure.unavailable); return
            }
            guard let buffer, let image = Self.copyImage(buffer) else {
                sink.finish(throwing: Failure.unavailable)
                return
            }
            sink.yield(LiveScreenFrame(source: .init(image: image, display: display, scale: scale)))
        }

        static func copyImage(_ buffer: CVPixelBuffer) -> CGImage? {
            guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            guard width > 0, height > 0, width <= 1920, height <= 1920, stride >= width * 4,
                  stride <= CVPixelBufferGetDataSize(buffer) / height,
                  let base = CVPixelBufferGetBaseAddress(buffer),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let data = CFDataCreate(nil, base.assumingMemoryBound(to: UInt8.self), stride * height),
                  let provider = CGDataProvider(data: data) else { return nil }
            let bitmap = CGBitmapInfo.byteOrder32Little.union(.init(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                           space: space, bitmapInfo: bitmap, provider: provider, decode: nil, shouldInterpolate: true,
                           intent: .defaultIntent)
        }
    }
}
