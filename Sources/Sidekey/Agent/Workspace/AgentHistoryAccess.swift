import Foundation
import ImageIO
import WhytapCaseKit

/// Use the same bounded, completed entries people can see in History.
/// Never read the live pasteboard or fall back to a different category.
struct AgentHistoryAccess {
    let store: SQLiteHistoryStore
    var assets = HistoryStoreLocation.defaultAssetsDirectory

    @MainActor
    func perform(_ turn: AgentWorkTurn, _ command: AgentWorkCommand, _ args: AgentFields) async throws -> AgentWorkResult {
        guard let mode = HistoryStripMode(rawValue: try args.string("kind")) else { throw AgentWorkError.invalid }
        let rows = await cards(mode)
        try turn.validate()
        if command == .historySearch {
            try args.check(["kind", "query", "limit"])
            let query = try args["query"].map { _ in try args.string("query", max: 200) }
            let limit = try args.number("limit", in: 1...20, default: 5)
            let entries = rows.compactMap { card -> AppControlValue? in
                let content = Self.content(card)
                if let query, !content.localizedCaseInsensitiveContains(query) { return nil }
                return .object(["id": .string(card.id),
                                "date": .string(ISO8601DateFormatter().string(from: card.createdAt)),
                                "preview": .string(String(content.prefix(160)))])
            }
            return AgentWorkResult(data: ["items": .array(Array(entries.prefix(limit))),
                                          "scope": .string("Recent History rows only")])
        }
        try args.check(["kind", "id", "read"])
        let id = try args.string("id")
        let selected: HistoryStripCard?
        switch id {
        case "latest_image":
            guard mode == .clipboard else { throw AgentWorkError.invalid }
            selected = rows.first { card in
                if case .clipboard(let copy) = card, case .image = copy.payload { return true }
                return false
            }
        case "latest": selected = rows.first
        default: selected = rows.first { $0.id == id }
        }
        guard let card = selected else {
            throw AgentWorkError.issue("missing_item", "This entry is not in recent History. Do not substitute a different row.")
        }
        var result: AgentWorkResult
        if case .clipboard(let copy) = card, case let .image(payload) = copy.payload {
            let source = try await image(payload)
            try turn.validate()
            let mode = try args.choice("read", ["none", "text", "image"], default: "none")
            result = try await turn.inspect(AgentWorkTurn.newShot(source), read: mode, offset: 0, command: .historyRead)
        } else {
            guard args["read"] == nil else { throw AgentWorkError.invalid }
            result = try turn.createDraft(Self.content(card))
        }
        turn.store.references["history"] = card.id
        result.data["historyID"] = .string(card.id)
        return result
    }

    private func cards(_ mode: HistoryStripMode) async -> [HistoryStripCard] {
        HistoryStripFeed(store: store).cards(for: mode)
    }

    private static func content(_ card: HistoryStripCard) -> String {
        switch card {
        case .drop(let item): return item.formattedText
        case .agent(let item): return item.responseMarkdown
        case .clipboard(let item):
            switch item.payload {
            case .image: return "[image]"
            case .text(let text): return text
            case .fileURLs(let files): return files.filter(\.isFileURL).map(\.path).joined(separator: "\n")
            }
        }
    }

    /// Resolve only an app-owned sidecar. A filename supplied by the
    /// model, a URL in a clipboard row and a link never become file reads.
    private func image(_ payload: ClipboardImagePayload) async throws -> AgentShotSource {
        let url = payload.sidecarURL(in: assets)
        let missing = AgentWorkError.issue("image_unavailable", "This History image is missing or cannot be opened.")
        guard ["png", "jpg", "jpeg", "heic", "tif", "tiff"].contains(payload.fileExtension.lowercased()),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 80_000_000,
              let file = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw missing }
        return try Self.decode(file)
    }

    static func decodeImage(_ data: Data) async throws -> AgentShotSource {
        guard data.count <= 80_000_000, let file = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw AgentWorkError.issue("image_unavailable", "The clipboard image is missing or too large.")
        }
        return try decode(file)
    }

    static func decode(_ file: CGImageSource, maxPixelSize: Int = .max) throws -> AgentShotSource {
        let missing = AgentWorkError.issue("image_unavailable", "This image cannot be opened or exceeds Shot's size limit.")
        guard let props = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              (1...32_768).contains(width), (1...32_768).contains(height), width * height <= 40_000_000 else { throw missing }
        try Task.checkCancellation()
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(width, height))]
        guard let image = CGImageSourceCreateThumbnailAtIndex(file, 0, options as CFDictionary) else { throw missing }
        return AgentShotSource(image: image, display: 0, scale: 1)
    }
}
