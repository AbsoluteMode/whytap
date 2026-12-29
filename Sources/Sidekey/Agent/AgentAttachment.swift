import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// A snapshot of a local choice. No URL survives loading. The preview and
/// request use the same decoded pixels, even if the original later changes.
struct AgentAttachment: Identifiable, Equatable, Sendable {
    let id = UUID()
    let name: String
    let text: String?
    let images: [Data]
    let imageData: Data?
    let visualTokens: Int

    enum Failure: LocalizedError {
        case unreadable, unsupported, empty, oversized, context, invalidImage, invalidPDF

        var errorDescription: String? {
            switch self {
            case .unreadable: return "Choose a readable, regular local file."
            case .unsupported: return "Choose a still image, PDF, text or plain RTF file."
            case .empty: return "This file has no readable content."
            case .oversized: return "Choose a file up to 80 MB and keep the images together under 80 MB."
            case .context: return "The attachments exceed the Agent’s context. Choose less text or fewer pages."
            case .invalidImage: return "Choose a readable still image up to 40 megapixels."
            case .invalidPDF: return "Choose an unlocked PDF with readable pages."
            }
        }
    }

    // Use the existing Agent History input budget. Apply it again to the
    // complete set of compressed frames so a small PDF cannot expand without bound.
    static let byteLimit = 80_000_000

    private init(name: String, text: String? = nil, images: [Data] = [], preview: Data? = nil,
                 visualTokens: Int = 0) {
        self.name = name
        self.text = text
        self.images = images
        self.imageData = preview ?? images.first
        self.visualTokens = visualTokens
    }

    // Use the denser 28-pixel vision patches as a conservative estimate,
    // just as the existing text budget estimates two characters per token.
    private static func estimate(_ image: CGImage) -> Int {
        ((image.width + 27) / 28) * ((image.height + 27) / 28)
    }

    static func validate(_ items: [Self]) throws {
        var bytes = 0, characters = 0
        for item in items {
            bytes += item.images.reduce(0) { $0 + $1.count }
            characters += (item.text?.count ?? 0) + 2 * item.visualTokens
            guard bytes <= byteLimit else { throw Failure.oversized }
            guard characters < NativeAgentModel.maximumTextBudget else { throw Failure.context }
        }
    }

    /// Call off the main actor, only for a URL explicitly supplied by the user.
    static func load(fileURL url: URL) throws -> Self {
        try Task.checkCancellation()
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
              !url.path.utf8.contains(0) else { throw Failure.unreadable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.unreadable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.unreadable }
        guard info.st_size > 0 else { throw Failure.empty }
        guard info.st_size <= byteLimit else { throw Failure.oversized }
        guard let data = try? file.read(upToCount: Int(info.st_size) + 1),
              data.count == info.st_size else { throw Failure.unreadable }
        try Task.checkCancellation()
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)
        if type == .pdf || data.starts(with: "%PDF-".utf8) {
            return try pdf(data, name: name)
        }
        // ImageIO may construct a source for arbitrary bytes, including text.
        if type?.conforms(to: .image) == true
            || CGImageSourceCreateWithData(data as CFData, nil).flatMap({ CGImageSourceGetType($0) }) != nil {
            return try image(data, name: name)
        }
        // Four bytes per Unicode scalar can fill the largest Agent context.
        guard data.count <= 4 * NativeAgentModel.maximumTextBudget else { throw Failure.context }
        let content: String?
        if type == .rtf || data.starts(with: #"{\rtf"#.utf8) {
            guard data.starts(with: #"{\rtf"#.utf8),
                  String(decoding: data, as: UTF8.self).range(
                    of: #"\\(?:pict|object|filetbl|field|NeXTGraphic|bin)\b"#,
                    options: [.regularExpression, .caseInsensitive]) == nil,
                  let rtf = NSAttributedString(rtf: data, documentAttributes: nil),
                  !rtf.containsAttachments else { throw Failure.unsupported }
            content = rtf.string
        } else if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            content = String(data: data, encoding: .utf16)
        } else {
            content = String(data: data, encoding: .utf8)
        }
        guard let content, !content.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control && !CharacterSet.whitespacesAndNewlines.contains($0)
        }) else { throw Failure.unsupported }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
        let result = Self(name: name, text: content)
        try validate([result])
        return result
    }

    static func load(imageData: Data) throws -> Self {
        try image(imageData, name: "Image")
    }

    private static func image(_ data: Data, name: String) throws -> Self {
        try Task.checkCancellation()
        guard data.count <= byteLimit else { throw Failure.oversized }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              [UTType.jpeg, .png, .gif, .tiff, .heic, .heif, .webP, .bmp].contains(type),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete
        else { throw Failure.invalidImage }
        do {
            let sample = try AgentHistoryAccess.decode(source, maxPixelSize: 1920)
            return Self(name: name, images: [try AgentShotOutput.jpegData(sample.image, whiteBackground: true)],
                        visualTokens: estimate(sample.image))
        } catch {
            try Task.checkCancellation()
            throw Failure.invalidImage
        }
    }

    /// Plain text pages need no vision model. Pages with an image or
    /// form resource, or no usable text, go as visible pixels instead. Never
    /// silently discard a scan or attach selected pages of a failed document.
    private static func pdf(_ data: Data, name: String) throws -> Self {
        guard let document = PDFDocument(data: data), !document.isLocked,
              document.pageCount > 0 else { throw Failure.invalidPDF }
        var images: [Data] = []
        var pages: [String] = []
        var preview: Data?
        var bytes = 0, characters = 0, tokens = 0
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let item = document.page(at: index), let page = item.pageRef else { throw Failure.invalidPDF }
            let label = "Page \(index + 1)"
            // The text layer omits fields and markup. Ordinary link hit
            // areas should not turn a text document into an image request.
            let hasMarkup = item.annotations.contains { $0.shouldDisplay && $0.type != "Link" }
            if !hasMarkup, !hasGraphics(page), let content = item.string,
               !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if index == 0 { preview = try render(item, edge: 192).data }
                pages.append(label + "\n" + content)
            } else {
                let frame = try autoreleasepool { try render(item, edge: 1920) }
                bytes += frame.data.count
                guard bytes <= byteLimit else { throw Failure.oversized }
                tokens += frame.tokens
                images.append(frame.data)
                pages.append(label + " is image \(images.count).")
            }
            characters += pages[index].count + 2
            guard characters + 2 * tokens < NativeAgentModel.maximumTextBudget else { throw Failure.context }
        }
        return Self(name: name, text: pages.joined(separator: "\n\n"), images: images, preview: preview,
                    visualTokens: tokens)
    }

    private static func hasGraphics(_ page: CGPDFPage) -> Bool {
        // An XObject may come from inherited resources. Inline images have
        // no XObject at all. Check actual drawing operators on each page.
        guard let table = CGPDFOperatorTableCreate() else { return true }
        defer { CGPDFOperatorTableRelease(table) }
        for op in ["Do", "BI", "sh", "S", "s", "B", "B*", "b", "b*", "f", "f*"] {
            CGPDFOperatorTableSetCallback(table, op) { _, info in
                info?.assumingMemoryBound(to: Bool.self).pointee = true
            }
        }
        let content = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(content) }
        var found = false
        return withUnsafeMutablePointer(to: &found) { flag in
            let scanner = CGPDFScannerCreate(content, table, flag)
            defer { CGPDFScannerRelease(scanner) }
            return !CGPDFScannerScan(scanner) || flag.pointee
        }
    }

    private static func render(_ item: PDFPage, edge: CGFloat) throws -> (data: Data, tokens: Int) {
        guard let page = item.pageRef else { throw Failure.invalidPDF }
        let box = page.getBoxRect(.cropBox)
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { throw Failure.invalidPDF }
        let rotated = page.rotationAngle % 180 != 0
        let ratio = max(box.width, box.height)
        let width = max(1, Int(edge * ((rotated ? box.height : box.width) / ratio)))
        let height = max(1, Int(edge * ((rotated ? box.width : box.height) / ratio)))
        guard let context = AgentShotRenderer.bitmap(width, height) else { throw Failure.invalidPDF }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        // PDFKit handles crop and rotation. Unlike drawPDFPage it also
        // paints visible form values and Preview annotations.
        let size = CGSize(width: rotated ? box.height : box.width, height: rotated ? box.width : box.height)
        context.scaleBy(x: rect.width / size.width, y: rect.height / size.height)
        item.displaysAnnotations = true
        item.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw Failure.invalidPDF }
        do { return (try AgentShotOutput.jpegData(image), estimate(image)) }
        catch {
            try Task.checkCancellation()
            throw Failure.invalidPDF
        }
    }
}
