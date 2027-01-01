import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Only user-chosen files and image representations. A URL pasted as text
/// stays text, and multiple representations of one image produce one item.
enum AgentAttachmentSource: Sendable {
    case file(URL)
    case image(Data)
    case unreadable

    static let types: [NSPasteboard.PasteboardType] = [.fileURL] +
        [UTType.png, .jpeg, .heic, .heif, .tiff, .webP, .gif, .bmp].map { .init($0.identifier) }

    @MainActor static func accepts(_ board: NSPasteboard) -> Bool {
        board.availableType(from: types) != nil
    }

    @MainActor static func read(_ board: NSPasteboard) -> [Self] {
        guard accepts(board) else { return [] }
        return (board.pasteboardItems ?? []).compactMap { item in
            guard let type = item.availableType(from: types) else { return nil }
            if type == .fileURL {
                guard let string = item.string(forType: type), let url = URL(string: string),
                      url.isFileURL else { return .unreadable }
                return .file(url)
            }
            return item.data(forType: type).map(Self.image) ?? .unreadable
        }
    }

    func load() throws -> AgentAttachment {
        switch self {
        case .file(let url): return try AgentAttachment.load(fileURL: url)
        case .image(let data): return try AgentAttachment.load(imageData: data)
        case .unreadable: throw AgentAttachment.Failure.unreadable
        }
    }
}

@MainActor
final class AgentComposerAttachments {
    enum State {
        case pending(AgentAttachmentSource)
        case ready(AgentAttachment, CGImage?)
        case failed(String)
    }

    struct Item: Identifiable {
        let id = UUID()
        var state: State
    }

    private(set) var items: [Item] = []
    private var loading: UUID?
    private var worker: Task<Void, Never>?
    var onChange: () -> Void = {}

    /// Return must never silently submit only part of a draft.
    var submission: [AgentAttachment]? {
        let values = loaded
        return values.count == items.count ? values : nil
    }

    private var loaded: [AgentAttachment] {
        items.compactMap { if case .ready(let file, _) = $0.state { return file }; return nil }
    }

    func add(_ sources: [AgentAttachmentSource]) {
        guard !sources.isEmpty else { return }
        items += sources.map { Item(state: .pending($0)) }
        advance()
    }

    func remove(_ id: UUID) {
        if id == loading { cancelRead() }
        items.removeAll { $0.id == id }
        advance()
    }

    func clear() {
        guard !items.isEmpty else { return }
        cancelRead()
        items.removeAll()
        onChange()
    }

    private func cancelRead() {
        worker?.cancel()
        worker = nil
        loading = nil
    }

    /// Decode serially in selection order. A cancelled worker cannot populate
    /// a reopened composer, even if the previous file finishes reading late.
    private func advance() {
        onChange()
        guard loading == nil, let next = items.first(where: {
            if case .pending = $0.state { return true }
            return false
        }), case .pending(let source) = next.state else { return }
        let id = next.id
        loading = id
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let file = try source.load()
                try Task.checkCancellation()
                let thumbnail = file.imageData.flatMap(Self.thumbnail)
                await self?.finish(id, with: .ready(file, thumbnail))
            } catch {
                guard !Task.isCancelled else { return }
                let message = (error as? AgentAttachment.Failure)?.errorDescription ?? "Couldn’t read this file."
                await self?.finish(id, with: .failed(message))
            }
        }
    }

    private func finish(_ id: UUID, with state: State) {
        guard loading == id, let index = items.firstIndex(where: { $0.id == id }) else { return }
        worker = nil
        loading = nil
        do {
            if case .ready(let file, _) = state { try AgentAttachment.validate(loaded + [file]) }
            items[index].state = state
        } catch {
            items[index].state = .failed(error.localizedDescription)
        }
        advance()
    }

    nonisolated private static func thumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 160
        ] as CFDictionary)
    }
}
