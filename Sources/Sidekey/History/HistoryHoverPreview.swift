import AppKit
import ImageIO
import SwiftUI

/// Pure decisions for the History hover preview bubble: when a row needs
/// one, and how large an image renders. Kept UI-free so it is unit-testable.
enum HistoryHoverPreviewPolicy {
    static let bubbleWidth: CGFloat = 280
    static let bubbleMaxContentHeight: CGFloat = 360
    static let contentPadding: CGFloat = 8
    /// Font of the row's one-line label — used to measure whether the text
    /// actually fits the row's text slot.
    static let rowTextFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)

    /// Preview text: surrounding whitespace/newlines stripped so the bubble
    /// hugs the actual content — clipboard text often carries trailing
    /// newlines that would otherwise inflate the bubble with empty space.
    static func previewText(for card: HistoryStripCard) -> String {
        HistoryHoverContent.displayText(for: card)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func needsPreview(for card: HistoryStripCard, availableTextWidth: CGFloat, edge: Bool = false) -> Bool {
        if case .clipboard(let c) = card {
            switch c.payload {
            case .image, .fileURLs: return true
            case .text: break
            }
        }
        let text = previewText(for: card)
        if text.contains(where: \.isNewline) { return true }
        let font = edge ? NSFont.systemFont(ofSize: 12, weight: .medium) : rowTextFont
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return width > availableTextWidth
    }

    /// «Optimal» image size: natural when it fits the cap, aspect-fit
    /// downscale otherwise — never upscaled.
    static func imageDisplaySize(natural: CGSize, cap: CGSize) -> CGSize {
        guard natural.width > 0, natural.height > 0 else { return .zero }
        let scale = min(1, min(cap.width / natural.width, cap.height / natural.height))
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    /// `true` when `text` laid out at `width` exceeds the bubble's max
    /// content height — the bubble then applies a bottom fade-out mask.
    static func textOverflowsVertically(_ text: String, width: CGFloat) -> Bool {
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 11)]
        )
        return bounds.height > bubbleMaxContentHeight
    }

}

/// Serialize thumbnail work separately from the UI. When scrolling quickly,
/// skip previews the pointer already left, including requests queued while
/// a large image was decoding.
actor HistoryHoverImageLoader {
    static let shared = HistoryHoverImageLoader()
    private static let maximumPixels = 2 * Int(HistoryHoverPreviewPolicy.bubbleMaxContentHeight)

    func preview(for payload: ClipboardImagePayload, assetsDirectory: URL?) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if let sourceURL = assetsDirectory.map(payload.sidecarURL(in:)),
           FileManager.default.fileExists(atPath: sourceURL.path),
           let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
           let image = Self.decode(source) {
            return image
        }
        // A clipboard entry can outlive its original image on disk.
        return Task.isCancelled ? nil : Self.embedded(payload)
    }

    /// The embedded thumbnail is tiny and already in memory. A preview
    /// with no image store can use it in the first sizing pass.
    static func embedded(_ payload: ClipboardImagePayload) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(payload.thumbnailData as CFData, nil) else { return nil }
        return decode(source)
    }

    private static func decode(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maximumPixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct HistoryHoverPreviewAnchor: Equatable {
    let card: HistoryStripCard
    /// Hovered row frame in the island hover-zone coordinate space.
    let rowFrame: CGRect
}

/// The surface of a preview bubble left of the drawer: a solid dark plate
/// with a hairline rim, the same one the To-do and Calendar previews draw.
/// The bubble lies over other apps' windows, and the drawer's macOS 26+
/// Regular glass adapts to what is behind it: over a bright window a card
/// this small turns light and its white text disappears.
// WHY: .project-docs/decisions/2026-11-30-history-preview-solid-plate.md
enum HoverPreviewPlate {
    static let fill = Color(white: 0.14)
    static let rim = Color.white.opacity(0.16)
}

extension View {
    func hoverPreviewPlate(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background {
            shape.fill(HoverPreviewPlate.fill)
                .overlay(shape.strokeBorder(HoverPreviewPlate.rim, lineWidth: 0.5))
        }
    }
}

/// Non-interactive preview shown to the LEFT of the hover panel while a
/// row with overflowing / visual content is hovered.
struct HistoryHoverPreviewBubble: View {
    let card: HistoryStripCard
    /// Root of the clipboard image sidecar store; `nil` falls back to the
    /// 64×64 thumbnail bytes embedded in the payload.
    let assetsDirectory: URL?

    @State private var resolved: (id: UUID, image: CGImage?)?

    var body: some View {
        if let assetsDirectory, case .clipboard(let entry) = card, case .image(let payload) = entry.payload,
           resolved?.id != payload.uuid {
            // Keep the plate hidden until this exact row is ready. Merely
            // moving its anchor must not start another read.
            Color.clear.frame(width: 0, height: 0)
                .task(id: payload.uuid) {
                    let image = await HistoryHoverImageLoader.shared.preview(for: payload, assetsDirectory: assetsDirectory)
                    guard !Task.isCancelled else { return }
                    resolved = (payload.uuid, image)
                }
        } else {
            // Use a solid plate to keep white text legible over bright windows.
            // WHY: .project-docs/decisions/2026-11-30-history-preview-solid-plate.md
            content
                .padding(HistoryHoverPreviewPolicy.contentPadding)
                .hoverPreviewPlate(cornerRadius: 11)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch card {
        case .agent, .drop:
            textBody(HistoryHoverPreviewPolicy.previewText(for: card))
        case .clipboard(let c):
            switch c.payload {
            case .text: textBody(HistoryHoverPreviewPolicy.previewText(for: card))
            case .image(let payload):
                imageBody(assetsDirectory == nil ? HistoryHoverImageLoader.embedded(payload) : resolved?.image)
            case .fileURLs(let urls): filesBody(urls)
            }
        }
    }

    @ViewBuilder
    private func textBody(_ text: String) -> some View {
        let width = HistoryHoverPreviewPolicy.bubbleWidth
            - HistoryHoverPreviewPolicy.contentPadding * 2
        let base = Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.88))
        // NB: no `.frame(maxHeight:)` here — with a tall parent proposal that
        // modifier GROWS the view to the cap (greedy, like `maxWidth:
        // .infinity`), inflating short previews with empty space. Short text
        // hugs its content; only overflowing text gets the fixed-height
        // clip + bottom fade.
        if HistoryHoverPreviewPolicy.textOverflowsVertically(text, width: width) {
            base
                .frame(
                    width: width,
                    height: HistoryHoverPreviewPolicy.bubbleMaxContentHeight,
                    alignment: .topLeading
                )
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.88),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )
        } else {
            base
                .frame(width: width, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func imageBody(_ preview: CGImage?) -> some View {
        if let image = preview {
            let cap = CGSize(
                width: HistoryHoverPreviewPolicy.bubbleWidth
                    - HistoryHoverPreviewPolicy.contentPadding * 2,
                height: HistoryHoverPreviewPolicy.bubbleMaxContentHeight
            )
            let natural = CGSize(width: image.width, height: image.height)
            let size = HistoryHoverPreviewPolicy.imageDisplaySize(natural: natural, cap: cap)
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            Text("Image unavailable")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    private func filesBody(_ urls: [URL]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(urls, id: \.self) { url in
                Text(url.lastPathComponent)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(
            width: HistoryHoverPreviewPolicy.bubbleWidth
                - HistoryHoverPreviewPolicy.contentPadding * 2,
            alignment: .topLeading
        )
    }
}
