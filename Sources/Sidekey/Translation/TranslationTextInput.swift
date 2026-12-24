import AppKit
import SwiftUI

/// The two bands share the actual height of the palette, including during
/// a live resize. Leave the lower band at least enough room for its chips.
/// If both texts are long on a short display, give each about half.
struct TranslationPaletteLayout {
    static let minimumInput: CGFloat = 28
    static let verticalPadding: CGFloat = 18
    static let compactHeight: CGFloat = 140
    static let resultPadding: CGFloat = 14
    static let maximumLines = 10
    // SwiftUI's 24 pt medium result lays out in 28 pt lines.
    private static let resultLine: CGFloat = 28

    var inputHeight = minimumInput
    var lineHeight: CGFloat = 26
    var resultHeight: CGFloat = 0

    var edge = false
    var detachedTargets = false

    var rowGap: CGFloat { edge ? EdgeTranslationLayout.rowGap : 0 }
    var inputInset: CGFloat { edge ? (EdgeInputLayout.diameter - Self.minimumInput) / 2 : Self.verticalPadding }
    var outputInset: CGFloat { edge ? 12 : Self.resultPadding }
    private var line: CGFloat { edge ? 24 : Self.resultLine }

    private var result: CGFloat {
        if detachedTargets { return EdgeTranslationLayout.targetHeight }
        let compactResult = edge ? EdgeInputLayout.diameter : Self.compactHeight - Self.minimumInput - 2 * inputInset
        let limit = line * CGFloat(Self.maximumLines) + 2 * outputInset
        return min(max(compactResult, resultHeight), limit)
    }
    var idealHeight: CGFloat { inputHeight + 2 * inputInset + rowGap + result }

    func editorHeight(in height: CGFloat) -> CGFloat {
        let available = height - 2 * inputInset - rowGap
        let reserved = min(result, max(edge ? EdgeInputLayout.diameter : 56, available / 2))
        if inputHeight + reserved <= available { return inputHeight }
        let lines = floor((available - reserved) / lineHeight)
        return min(inputHeight, max(Self.minimumInput, lines * lineHeight))
    }

    /// A manual resize can leave only the chip strip's height for an answer.
    /// Give the text a full line before spending space on padding.
    func visibleOutputInset(in height: CGFloat) -> CGFloat {
        guard edge else { return outputInset }
        let band = height - editorHeight(in: height) - 2 * inputInset - rowGap
        return min(outputInset, max(0, floor((band - line) / 2)))
    }

    /// Keep a partial next line out of the rounded bottom of the panel.
    func resultInset(in height: CGFloat) -> CGFloat {
        let room = height - editorHeight(in: height) - rowGap - 2 * (inputInset + visibleOutputInset(in: height))
        guard room >= line, resultHeight > room + 2 * outputInset else { return 0 }
        return room.truncatingRemainder(dividingBy: line)
    }
}

/// Keep one native editor and its selection, undo stack and scroll position
/// when the result changes or the palette grows.
struct TranslationTextInput: NSViewRepresentable {
    @Binding var text: String
    let presentation: TranslationWindowController.Presentation
    var submit: () -> Void
    var measure: (CGFloat, CGFloat) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = TranslationInputScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.horizontalScrollElasticity = .none

        let editor = TranslationInputEditor(usingTextLayoutManager: false)
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.textColor = .labelColor
        editor.insertionPointColor = .controlAccentColor
        editor.font = .systemFont(ofSize: 22)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.setAccessibilityLabel("Text to translate")
        editor.setAccessibilityHelp("Press Return to translate. Choose the target language below. Click the translation to copy it.")
        scroll.documentView = editor
        presentation.inputEditor = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? TranslationInputEditor else { return }
        editor.submit = submit
        editor.measure = measure
        editor.edited = { text = $0 }
        let pointSize: CGFloat = presentation.edge == nil ? 22 : 20
        if editor.font?.pointSize != pointSize {
            editor.font = .systemFont(ofSize: pointSize)
            editor.measureAfterLayout()
        }
        if editor.string != text, !editor.hasMarkedText() {
            editor.string = text
            editor.measureAfterLayout()
        }
    }
}

/// A result may take part of the editor's viewport on short displays. Keep
/// the caret visible only if the reader hasn't already scrolled away from it.
private final class TranslationInputScrollView: NSScrollView {
    override func setFrameSize(_ newSize: NSSize) {
        guard newSize.height < bounds.height, let window,
              let editor = documentView as? NSTextView, window.firstResponder === editor,
              editor.selectedRange().length == 0 else {
            super.setFrameSize(newSize)
            return
        }
        let selection = editor.selectedRange()
        let screenRect = editor.firstRect(forCharacterRange: selection, actualRange: nil)
        let caret = editor.convert(window.convertFromScreen(screenRect), from: nil)
        let visible = editor.visibleRect.contains(NSPoint(x: caret.midX, y: caret.midY))
        super.setFrameSize(newSize)
        if visible { editor.scrollRangeToVisible(selection) }
    }
}

final class TranslationInputEditor: NSTextView {
    var submit: (() -> Void)?
    var edited: ((String) -> Void)?
    var measure: ((CGFloat, CGFloat) -> Void)?
    private var pendingMeasurement = false

    override func didChangeText() {
        super.didChangeText()
        edited?(string)
        measureAfterLayout()
        // A pasteboard replacement can move the selection after AppKit's
        // normal scroll. Reveal it once per edit, never on a result refresh.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.firstResponder === self, self.selectedRange().length == 0 else { return }
            self.scrollRangeToVisible(self.selectedRange())
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changedWidth = frame.width != newSize.width
        super.setFrameSize(newSize)
        if changedWidth { measureAfterLayout() }
    }

    /// Use the editor's own wrapped lines, including a final empty line.
    /// Coalesce AppKit's width changes and publish outside SwiftUI layout.
    func measureAfterLayout() {
        guard !pendingMeasurement else { return }
        pendingMeasurement = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingMeasurement = false
            guard self.window != nil, let manager = self.layoutManager,
                  let container = self.textContainer, container.size.width > 0, let font = self.font else { return }
            let line = manager.defaultLineHeight(for: font)
            let limit = line * CGFloat(TranslationPaletteLayout.maximumLines)
            let bounds = NSRect(x: 0, y: 0, width: container.size.width, height: limit)
            manager.ensureLayout(forBoundingRect: bounds, in: container)
            let height = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)
            self.measure?(max(TranslationPaletteLayout.minimumInput, ceil(min(height, limit))), line)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.isARepeat, event.keyCode == 36 || event.keyCode == 76, !hasMarkedText() { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.contains(.command),
           event.keyCode == 36 || event.keyCode == 76, !hasMarkedText() {
            if !event.isARepeat { submit?() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(insertNewline(_:)): submit?()
        case #selector(insertTab(_:)): window?.selectNextKeyView(self)
        case #selector(insertBacktab(_:)): window?.selectPreviousKeyView(self)
        case #selector(cancelOperation(_:)): window?.cancelOperation(self)
        default: super.doCommand(by: selector)
        }
    }
}
