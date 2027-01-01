import CoreGraphics
import Darwin
import Foundation
import WhytapShotText

/// When Vision returns a process-local model error, use one signed helper
/// with the exact same request and pixels. Never re-capture to recover OCR.
// WHY: .project-docs/decisions/2026-12-26-agent-objects.md
final class AgentShotRecognition: NSObject {
    static func prepareIfNeeded(_ sample: CGImage) async {
        do { _ = try ShotRecognition.recognize(sample) }
        catch {
            guard !Task.isCancelled else { return }
            _ = try? await isolated(sample)
        }
    }

    private static var executable: URL? {
        let file = "whytap-shot-ocr"
        let bundle = Bundle.main.bundleURL
        if bundle.pathExtension == "app" {
            return bundle.appendingPathComponent("Contents/Helpers/" + file)
        }
        #if DEBUG
        let fixture = Bundle(for: AgentShotRecognition.self).bundleURL
        if fixture.pathExtension == "xctest" {
            return fixture.deletingLastPathComponent().appendingPathComponent(file)
        }
        #endif
        return nil
    }

    static func isolated(_ image: CGImage, timeout: Duration = .seconds(50)) async throws -> [ShotRecognition] {
        try Task.checkCancellation()
        guard let executable, FileManager.default.isExecutableFile(atPath: executable.path),
              executable.standardizedFileURL.path == executable.resolvingSymlinksInPath().path else {
            throw AgentWorkError.unavailable
        }
        let png = try await AgentShotOutput.png(image, scale: 1)
        guard png.count <= ShotRecognition.inputLimit else { throw AgentWorkError.unavailable }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try Task.checkCancellation()
        try process.run()
        let timer = Task.detached {
            do { try await Task.sleep(for: timeout) } catch { return }
            if process.isRunning { process.terminate() }
        }
        defer { timer.cancel() }
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        // Child drains stdin in full before producing output.
                        try input.fileHandleForWriting.write(contentsOf: png)
                        try input.fileHandleForWriting.close()
                        var bytes = Data()
                        while let batch = try output.fileHandleForReading.read(upToCount: 65_536), !batch.isEmpty {
                            guard bytes.count + batch.count <= ShotRecognition.outputLimit else {
                                throw AgentWorkError.unavailable
                            }
                            bytes.append(batch)
                        }
                        process.waitUntilExit()
                        guard process.terminationStatus == 0 else { throw AgentWorkError.unavailable }
                        continuation.resume(returning: bytes)
                    } catch {
                        if process.isRunning { process.terminate() }
                        try? input.fileHandleForWriting.close()
                        try? output.fileHandleForReading.close()
                        continuation.resume(throwing: AgentWorkError.unavailable)
                    }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        return try JSONDecoder().decode([ShotRecognition].self, from: data)
    }
}
