import AppKit
import SwiftUI

enum IslandFillerEditorStyle {
    static let horizontalPadding: CGFloat = 12
    static let topPadding: CGFloat = 10
    static let rowSpacing: CGFloat = 8
    static let inputHeight: CGFloat = 30
    static let inputFontSize: CGFloat = 11
    static let inputTextVerticalInset: CGFloat = 7
    static let inputCursorWidth: CGFloat = 1.2
    static let inputCursorHeight: CGFloat = 16
    static let chipHeight: CGFloat = 24
    static let chipMaxWidth: CGFloat = 132
}

/// Chips editor for the Filler word list. Visual twin of
/// `IslandVocabularyEditorPanel` but fully synchronous — the list is local
/// (`IslandFillerViewModel` over `FillerTermsStore`), so no loading /
/// saving / error states. Kept as a separate component on purpose (vocab
/// and filler are different concepts; vocab is untouched).
struct IslandFillerEditorPanel: View {
    @ObservedObject var viewModel: IslandFillerViewModel

    @Environment(\.islandEdgeStyle) private var edge

    private var rejection: String? {
        switch viewModel.lastRejection {
        case .empty: "Enter a filler word."
        case .duplicate: "This word is already on the list."
        case .tooLong: "Use up to \(FillerTermsStore.maxTermLength) characters."
        case .tooMany: "The list is full. Remove an entry to add another."
        case nil: nil
        }
    }

    @State private var inputFocused = false

    var body: some View {
        VStack(spacing: IslandFillerEditorStyle.rowSpacing) {
            fillerInput
                .frame(maxWidth: .infinity)
                .padding(.horizontal, IslandFillerEditorStyle.horizontalPadding)
                .padding(.top, IslandFillerEditorStyle.topPadding)

            if edge, let rejection {
                Text(rejection)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            }
            ZStack(alignment: .topLeading) {
                ScrollView(.vertical, showsIndicators: false) {
                    IslandFillerFlowLayout(spacing: 6) {
                        ForEach(viewModel.visibleTerms, id: \.self) { term in
                            IslandFillerChip(term: term) {
                                viewModel.removeTerm(term)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .edgeContentHeight(.fillerEditor, adding: rejection == nil ? 56 : 78)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, IslandFillerEditorStyle.horizontalPadding)
            .padding(.bottom, 8)
        }
        .onAppear {
            DispatchQueue.main.async {
                inputFocused = true
            }
        }
    }

    private var fillerInput: some View {
        ZStack(alignment: .leading) {
            if viewModel.query.isEmpty {
                Text(edge ? "Type a word to remove, then press Return" : "Add a filler word, press Enter")
                    .lineLimit(1)
                    .font(.system(size: edge ? 11.5 : 10.5, weight: .medium))
                    .foregroundStyle(IslandInk.color.opacity(edge ? 0.66 : 0.42))
                    .padding(.leading, 10)
                    .allowsHitTesting(false)
            }

            IslandFillerInputField(
                text: $viewModel.query,
                isFocused: inputFocused,
                onSubmit: {
                    viewModel.submitCurrentQuery()
                },
                onFocusChange: { if edge { inputFocused = $0 } }
            )
            .accessibilityLabel("Add a filler word")
            .padding(.horizontal, 10)
        }
        .frame(height: IslandFillerEditorStyle.inputHeight)
        .modifier(EdgeEditorSurface(focused: inputFocused, invalid: viewModel.lastRejection != nil, border: inputBorderColor))
    }

    private var inputBorderColor: Color {
        if viewModel.lastRejection != nil {
            return Color.red.opacity(0.62)
        }
        return IslandInk.color.opacity(0.18)
    }
}

struct IslandFillerChip: View {
    let term: String
    let onRemove: () -> Void

    @State private var hovering = false
    @Environment(\.islandEdgeStyle) private var edge

    var body: some View {
        if edge {
            EdgeTermChip(term: term, remove: onRemove)
        } else {
            originalChip
        }
    }

    private var originalChip: some View {
        HStack(spacing: 5) {
            Text(term)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(IslandInk.color.opacity(0.90))
                .lineLimit(1)
                .truncationMode(.tail)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(IslandInk.color.opacity(hovering ? 0.92 : 0.58))
                    .frame(width: 13, height: 13)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(maxWidth: IslandFillerEditorStyle.chipMaxWidth)
        .frame(height: IslandFillerEditorStyle.chipHeight)
        .background(
            Capsule()
                .fill(IslandInk.color.opacity(hovering ? 0.18 : 0.11))
        )
        .overlay(
            Capsule()
                .stroke(IslandInk.color.opacity(hovering ? 0.24 : 0.10), lineWidth: 0.7)
        )
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel(term)
    }
}

struct IslandFillerFlowLayout: Layout {
    let spacing: CGFloat

    init(spacing: CGFloat) {
        self.spacing = spacing
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let availableWidth = max(proposal.width ?? 1, 1)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let width = min(size.width, availableWidth)
            if x > 0, x + width > availableWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }

            x += width + spacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(
            width: availableWidth,
            height: subviews.isEmpty ? 0 : y + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let availableWidth = max(bounds.width, 1)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let width = min(size.width, availableWidth)
            if x > 0, x + width > availableWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }

            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: size.height)
            )

            x += width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

@MainActor
struct IslandFillerInputField: NSViewRepresentable {
    @Binding var text: String
    let isFocused: Bool
    let onSubmit: () -> Void
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> IslandFillerTextView {
        let textView = IslandFillerTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.onFocusChange = onFocusChange
        textView.string = text
        textView.shouldAutoFocusOnWindowAttach = isFocused
        Self.configure(textView)
        return textView
    }

    func updateNSView(_ textView: IslandFillerTextView, context: Context) {
        context.coordinator.parent = self
        textView.delegate = context.coordinator
        textView.onFocusChange = onFocusChange
        textView.shouldAutoFocusOnWindowAttach = isFocused
        Self.configure(textView)

        if textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            let location = min(selectedRange.location, text.utf16.count)
            textView.setSelectedRange(NSRange(location: location, length: 0))
        }

        if isFocused, textView.window?.firstResponder !== textView {
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                if window.firstResponder !== textView {
                    window.makeFirstResponder(textView)
                }
            }
        }
    }

    static func dismantleNSView(_ textView: IslandFillerTextView, coordinator: Coordinator) {
        textView.onFocusChange = { _ in }
        textView.delegate = nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    private static func configure(_ textView: IslandFillerTextView) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .left
        paragraphStyle.lineBreakMode = .byClipping

        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesFindBar = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = IslandInk.ns.withAlphaComponent(0.92)
        textView.insertionPointColor = textView.fillerCursorColor
        textView.font = NSFont.systemFont(
            ofSize: IslandFillerEditorStyle.inputFontSize,
            weight: .medium
        )
        textView.alignment = .left
        textView.defaultParagraphStyle = paragraphStyle
        textView.typingAttributes = [
            .font: textView.font as Any,
            .foregroundColor: textView.textColor as Any,
            .paragraphStyle: paragraphStyle,
        ]
        textView.textContainerInset = NSSize(
            width: 0,
            height: IslandFillerEditorStyle.inputTextVerticalInset
        )
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.maximumNumberOfLines = 1
        textView.textContainer?.lineBreakMode = .byClipping
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width, .height]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: IslandFillerInputField

        init(parent: IslandFillerInputField) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string.replacingOccurrences(of: "\n", with: "")
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else {
                return false
            }
            parent.onSubmit()
            return true
        }
    }
}

@MainActor
final class IslandFillerTextView: NSTextView {
    var shouldAutoFocusOnWindowAttach = false
    var onFocusChange: (Bool) -> Void = { _ in }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange(false) }
        return accepted
    }

    var fillerCursorColor: NSColor {
        IslandInk.ns.withAlphaComponent(0.86)
    }

    override var acceptsFirstResponder: Bool { true }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard flag else { return }

        var cursorRect = rect
        cursorRect.size.width = IslandFillerEditorStyle.inputCursorWidth
        cursorRect.size.height = min(
            IslandFillerEditorStyle.inputCursorHeight,
            bounds.height
        )
        cursorRect.origin.y = bounds.midY - cursorRect.height / 2

        super.drawInsertionPoint(
            in: cursorRect,
            color: fillerCursorColor,
            turnedOn: flag
        )
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard shouldAutoFocusOnWindowAttach, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if window.firstResponder !== self {
                window.makeFirstResponder(self)
            }
        }
    }
}
