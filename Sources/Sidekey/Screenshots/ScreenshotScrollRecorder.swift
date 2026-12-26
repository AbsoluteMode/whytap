import CoreGraphics
import Foundation

/// A single writer owns the accepted strips. No AppKit references cross into
/// the matcher and a slow capture cannot build up a queue of full-size images.
private actor ScreenshotScrollFrames {
    private var stitcher: ScreenshotScrollStitcher?

    func accept(_ image: CGImage) throws -> (ScreenshotScrollStitcher.Update, Int) {
        try Task.checkCancellation()
        if let stitcher {
            let change = try stitcher.append(image)
            return (change, stitcher.pixelHeight)
        }
        stitcher = try ScreenshotScrollStitcher(first: image)
        return (.unchanged, image.height)
    }

    func finish() throws -> CGImage {
        guard let stitcher else { throw ScreenshotImageError.rendering }
        return try stitcher.finish()
    }
}

/// A wheel burst requests at most one outstanding sample plus one trailing
/// sample after the page settles. No polling while a page is stationary.
// WHY: docs/decisions/2026-12-26-shot-scroll-redact.md
@MainActor
final class ScreenshotScrollRecorder {
    enum Result { case finished(CGImage), failed, cancelled }
    typealias Capture = @MainActor () async throws -> CGImage

    private let frames = ScreenshotScrollFrames()
    private let capture: Capture
    private let status: (String, Bool, Bool) -> Void
    private let completion: (Result) -> Void
    private let timeout: Duration
    private var work: Task<Void, Never>?
    private var trailing: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var pending = false
    private var finishing = false
    private var stopped = false
    private var atLimit = false
    private var extended = false
    private var pixelHeight = 0

    init(capture: @escaping Capture, timeout: Duration = .seconds(5),
         status: @escaping (String, Bool, Bool) -> Void, completion: @escaping (Result) -> Void) {
        self.capture = capture
        self.timeout = timeout
        self.status = status
        self.completion = completion
    }

    func start(first: CGImage) {
        guard !stopped, work == nil, pixelHeight == 0 else { return }
        status("Preparing capture…", false, true)
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let (_, height) = try await frames.accept(first)
                guard !stopped else { return }
                pixelHeight = height
                status("Scroll down slowly · \(height) px", false, false)
                await pump()
            } catch { end(.failed) }
        }
    }

    func didScroll() {
        guard !stopped, !finishing, !atLimit else { return }
        requestSample()
        trailing?.cancel()
        trailing = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.trailing = nil
            self?.requestSample()
        }
    }

    private func requestSample() {
        guard !stopped, !atLimit else { return }
        pending = true
        if work == nil { work = Task { [weak self] in await self?.pump() } }
    }

    func finish() {
        guard !stopped, !finishing, extended || pending || trailing != nil else { return }
        finishing = true
        status("Building screenshot…", false, true)
        // Let the last animated wheel event settle before committing.
        if work == nil, trailing == nil { work = Task { [weak self] in await self?.pump() } }
    }

    func cancel() { end(.cancelled) }

    func stop() {
        stopped = true
        work?.cancel(); work = nil
        deadline?.cancel(); deadline = nil
        trailing?.cancel(); trailing = nil
    }

    private func end(_ result: Result) {
        guard !stopped else { return }
        stop()
        completion(result)
    }

    private func pump() async {
        do {
            while !stopped, pending, !atLimit {
                pending = false
                let began = ContinuousClock.now
                deadline = Task { [weak self, timeout] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.end(.failed)
                }
                let image = try await capture()
                deadline?.cancel(); deadline = nil
                try Task.checkCancellation()
                let (update, height) = try await frames.accept(image)
                guard !stopped else { return }
                pixelHeight = height
                switch update {
                case .appended, .unchanged:
                    if update == .appended { extended = true }
                    status("Scroll down slowly · \(height) px", extended, finishing)
                case .noMatch:
                    status("Lost overlap · Scroll back up slowly", extended, finishing)
                case .limit:
                    atLimit = true
                    trailing?.cancel(); trailing = nil
                    status("Limit reached · Finish this capture", extended, finishing)
                }
                if !atLimit, !finishing {
                    try await Task.sleep(until: began.advanced(by: .milliseconds(115)), clock: .continuous)
                }
            }
            if !stopped, finishing, trailing == nil {
                guard extended else {
                    finishing = false
                    work = nil
                    status("Scroll down slowly · \(pixelHeight) px", false, false)
                    return
                }
                let result = try await frames.finish()
                end(.finished(result))
            }
        } catch { end(.failed) }
        work = nil
    }
}
