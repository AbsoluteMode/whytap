import Foundation
import ImageIO
import WhytapShotText

// One frame from the parent, one response. No file names, window server,
// credentials, application startup, transcript logging or network clients.
// WHY: .project-docs/decisions/2026-12-26-agent-objects.md
func readFrame() throws -> CGImage? {
    var bytes = Data()
    while let chunk = try FileHandle.standardInput.read(upToCount: 65_536), !chunk.isEmpty {
        guard bytes.count + chunk.count <= ShotRecognition.inputLimit else { return nil }
        bytes.append(chunk)
    }
    guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
          let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = properties[kCGImagePropertyPixelWidth] as? Int, w > 0,
          let h = properties[kCGImagePropertyPixelHeight] as? Int, h > 0,
          w <= 42_000_000 / h else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

do {
    guard CommandLine.arguments.count == 1, let image = try readFrame() else { exit(2) }
    let output = try JSONEncoder().encode(ShotRecognition.recognize(image))
    guard output.count <= ShotRecognition.outputLimit else { exit(3) }
    try FileHandle.standardOutput.write(contentsOf: output)
} catch { exit(1) }
