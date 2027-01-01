import Foundation
import Vision

/// Relative (bottom-left) locations let the same decoder serve Retina,
/// non-Retina and clipboard pixels. No AppKit or app/Case dependency.
// WHY: .project-docs/decisions/2026-12-26-agent-objects.md
public struct ShotRecognition: Codable, Sendable {
    public let text: String
    public let line: CGRect
    public let words: [CGRect?]

    public static let inputLimit = 192 * 1024 * 1024
    public static let outputLimit = 16 * 1024 * 1024

    public static func ranges(_ text: String) -> [Range<String.Index>] {
        text.split { !$0.isLetter && !$0.isNumber }.map { $0.startIndex..<$0.endIndex }
    }

    public static func recognize(_ image: CGImage) throws -> [Self] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0
        let supported = try request.supportedRecognitionLanguages()
        let languages = ["en-US", "ru-RU"].filter(supported.contains)
        if !languages.isEmpty { request.recognitionLanguages = languages }
        for (stage, devices) in try request.supportedComputeStageDevices {
            if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                request.setComputeDevice(cpu, for: stage)
            }
        }
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        var rows: [Self] = []
        for line in request.results ?? [] {
            try Task.checkCancellation()
            guard let candidate = line.topCandidates(1).first, !candidate.string.isEmpty else { continue }
            let text = candidate.string
            let boxes = ranges(text).map { range in
                (try? candidate.boundingBox(for: range))?.boundingBox
            }
            rows.append(Self(text: text, line: line.boundingBox, words: boxes))
        }
        return rows
    }
}
