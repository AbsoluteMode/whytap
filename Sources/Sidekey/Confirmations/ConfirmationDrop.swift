import Combine
import SwiftUI

/// One optical surface per question, disclosure or independent action.
/// The owner of the prompt still decides when it can be answered.
// WHY: docs/decisions/2026-12-29-confirmation-drops.md
struct ConfirmationSurface: View {
    var radius: CGFloat = 18
    var lit = false
    var pressed = false
    var focused = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let solid = opaque || contrast == .increased
        let backdrop = IslandHoverBackdropPolicy.backdrop(
            nativeGlassAvailable: IslandHoverGlass.usesNativeLiquidGlass, reduceTransparency: solid)
        ZStack {
            IslandHoverBackdropView(backdrop: backdrop, cornerRadius: radius)
            shape.fill(Color(red: 0.038, green: 0.049, blue: 0.097).opacity(solid ? 0.32 : 0.44))
            shape.fill(LinearGradient(colors: [.white.opacity(0.084), .white.opacity(0.013),
                                               Color(red: 0.53, green: 0.64, blue: 0.96).opacity(0.09)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.fill(.white.opacity(pressed ? 0.23 : lit ? 0.115 : 0))
            // Only a hairline at rest. Native glass already supplies the
            // edge refraction, so avoid a second thick, grey contour.
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(lit ? 0.82 : 0.5), .white.opacity(0.09),
                                        .white.opacity(0.06), .white.opacity(lit ? 0.55 : 0.32)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: solid ? 1 : 0.55)
            if !solid {
                shape.strokeBorder(.white.opacity(lit ? 0.33 : 0.19), lineWidth: 1.25)
                    .blur(radius: 2.5)
                    .clipShape(shape)
            }
            if focused {
                shape.inset(by: 1.5).strokeBorder(.white.opacity(0.93), lineWidth: 1.5)
            }
        }
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    func confirmationSurface(radius: CGFloat = 18) -> some View {
        self.foregroundStyle(.white)
            .background { ConfirmationSurface(radius: radius) }
            .environment(\.colorScheme, .dark)
    }
}

/// The specular highlight never changes the layout or the first-click target.
struct ConfirmationButtonStyle: ButtonStyle {
    var focused = false
    var selected = false
    var radius: CGFloat = 18
    var destructive = false
    var pointerInside: Bool?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var keyboardFocus
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let press = enabled && (nativePressed || configuration.isPressed)
        let focus = enabled && (focused || keyboardFocus)
        let light = enabled && ((pointerInside ?? hovering) || focus)
        configuration.label
            .environment(\.confirmationHover, light || press)
            .foregroundStyle(destructive ? Color(red: 1, green: 0.83, blue: 0.85) : Color.white)
            .background { ConfirmationSurface(radius: radius, lit: light, pressed: press || selected, focused: focus) }
            .environment(\.colorScheme, .dark)
            .contentShape(Rectangle())
            .focusEffectDisabled()
            .opacity(enabled || selected ? 1 : 0.48)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: light)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.065), value: press)
    }
}

extension EnvironmentValues {
    @Entry var confirmationHover = false
    @Entry var confirmationModifierFlags: NSEvent.ModifierFlags? = nil
}

/// No keyboard event monitor. Share a sample of the modifier flags only
/// while one or more shortcut hints are on screen, including non-key panels.
private struct ConfirmationModifierHint: View {
    let contents: [KeycapContent]
    let embedded: Bool
    let selected: Bool
    let forcedOption: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.confirmationModifierFlags) private var providedFlags
    @State private var flags: NSEvent.ModifierFlags = []
    private static var modifiers: NSEvent.ModifierFlags {
        NSEvent.modifierFlags.intersection([.option, .command, .shift, .control])
    }

    private static let changes = Timer.publish(every: 0.045, tolerance: 0.01, on: .main, in: .common)
        .autoconnect().map { _ in modifiers }.removeDuplicates().share()

    var body: some View {
        let held = enabled && !HotkeyRecordingCapture.isActive ? (providedFlags ?? flags) : []
        var hint = HotkeyHintView(contents: IslandHoverHotkeyHint.compactKeys(contents), style: embedded ? .answerChip : .answer)
        hint.highlightedCaps = selected ? contents : Self.highlighted(held, forceOption: enabled && forcedOption)
        hint.highlightColor = Color(white: 0.97)
        return Group {
            if providedFlags == nil && contents.count > 1 && !selected && enabled {
                hint
                    .onAppear { flags = Self.modifiers }
                    .onReceive(Self.changes) { flags = $0 }
            } else {
                hint
            }
        }
        .fixedSize()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: hint.highlightedCaps)
    }

    static func highlighted(_ flags: NSEvent.ModifierFlags, forceOption: Bool) -> [KeycapContent] {
        var caps: [KeycapContent] = []
        if flags.contains(.control) { caps.append(.text(HotkeyGlyph.control)) }
        if flags.contains(.option) || forceOption { caps.append(.text(HotkeyGlyph.option)) }
        if flags.contains(.shift) { caps.append(.text(HotkeyGlyph.shift)) }
        if flags.contains(.command) { caps.append(.text(HotkeyGlyph.command)) }
        return caps
    }
}

extension HotkeyHintView {
    static func confirmation(_ contents: [KeycapContent], embedded: Bool = true, selected: Bool = false,
                             optionHeld: Bool = false) -> some View {
        ConfirmationModifierHint(contents: contents, embedded: embedded, selected: selected, forcedOption: optionHeld)
    }
}

/// Used in rows with a verb. If space is tight the keycaps get their own
/// line, keeping the verb and every modifier readable.
struct ConfirmationLabel: View {
    let title: String
    var contents: [KeycapContent] = []
    var symbol: String? = nil
    var leading = false
    var optionHeld = false
    var shortcutsEnabled = true
    var selected = false
    var height: CGFloat = 34

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                caption.fixedSize()
                if leading { Spacer(minLength: 0) }
                if !contents.isEmpty { hint }
            }
            VStack(spacing: 3) {
                caption.multilineTextAlignment(.center)
                if !contents.isEmpty { hint }
            }
            .padding(.vertical, 6)
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, minHeight: height)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(contents.map(\.spokenName).joined(separator: " "))
    }

    private var hint: some View {
        HotkeyHintView.confirmation(contents, selected: selected, optionHeld: optionHeld)
            .opacity(shortcutsEnabled ? 1 : 0.42)
            .disabled(!shortcutsEnabled)
    }

    private var caption: some View {
        HStack(spacing: 7) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                    .frame(width: 14).accessibilityHidden(true)
            }
            Text(verbatim: title).font(.system(size: 12.5, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The hover mark slides into the reserved space inside the lens. A remap
/// can remove the Y/N mnemonic, so in that case keep the mark visible.
struct ConfirmationKeyLabel: View {
    let affirmative: Bool
    let keys: [KeycapContent]
    var selected = false
    var optionHeld = false
    var height: CGFloat = 34
    @Environment(\.confirmationHover) private var hovered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let defaults = ConfirmationShortcuts.defaults
        let remapped = keys != (affirmative ? defaults.accept : defaults.decline).contents
        let showsMark = hovered || remapped || selected
        HStack(spacing: 1) {
            if showsMark {
                Image(systemName: affirmative ? "checkmark" : "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 10)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            HotkeyHintView.confirmation(keys, embedded: false, selected: selected, optionHeld: optionHeld)
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: showsMark)
        .contentShape(Rectangle())
    }

    static func width(_ contents: [KeycapContent]) -> CGFloat {
        var width: CGFloat = 0
        for key in IslandHoverHotkeyHint.compactKeys(contents) {
            var capWidth: CGFloat = 18
            if case let .text(text) = key {
                let font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
                capWidth = max(capWidth, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4)
            }
            width += capWidth + 2
        }
        let defaults = ConfirmationShortcuts.defaults
        let named = contents != defaults.accept.contents && contents != defaults.decline.contents
        return named ? max(64, width + 22) : 56
    }
}
