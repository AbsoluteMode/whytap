import SwiftUI

extension EnvironmentValues {
    @Entry var brightnessOpenedByKey = false
    @Entry var brightnessEdgeSide: IslandPosition? = nil
}

enum BrightnessStripLayout {
    static let width: CGFloat = 248
    static let actionsHeight: CGFloat = 26
    static let gap: CGFloat = 5
    static let inset: CGFloat = 4
    static let trackCenter = inset + actionsHeight + gap + 12
    static let height = actionsHeight + gap + 24 + inset * 2
    static let noticeHeight = height + gap + 20
}

/// The ring carries the sun. Hold and Extra act independently of the track.
// WHY: .project-docs/decisions/2026-10-18-brightness-tool.md
@MainActor
struct IslandBrightnessStrip: View {
    static let contentHeight = BrightnessStripLayout.noticeHeight
    static let unavailableText = "Brightness isn't adjustable on this display."

    @Environment(\.brightnessOpenedByKey) private var openedByKey
    @Environment(\.brightnessEdgeSide) private var edgeSide
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @ObservedObject private var controller: ScreenBrightnessController
    private let onBack: () -> Void

    init(controller: ScreenBrightnessController? = nil,
         onBack: @escaping () -> Void) {
        self.controller = controller ?? .shared
        self.onBack = onBack
    }

    private var side: IslandPosition { edgeSide ?? .left }
    private var mirrored: Bool { side == .right }
    private var alignment: Alignment {
        switch side {
        case .left: .leading
        case .right: .trailing
        case .top, .bottom: .center
        }
    }

    var body: some View {
        VStack(alignment: mirrored ? .leading : .trailing, spacing: BrightnessStripLayout.gap) {
            HStack(spacing: 1) {
                if mirrored { extra }
                BrightnessHoldButton(isOn: controller.isHoldingLevel, isEnabled: controller.isAvailable) {
                    controller.setHoldingLevel(!controller.isHoldingLevel)
                }
                if !mirrored { extra }
            }
            .padding(.horizontal, 2)
            .frame(height: BrightnessStripLayout.actionsHeight)
            .background { BrightnessSurface(opaque: opaque) }

            HStack(spacing: 4) {
                if !openedByKey && !mirrored { back }
                BrightnessCapsuleSlider(level: controller.level, isEnabled: controller.isAvailable,
                                        onChange: controller.setLevel,
                                        onEditingChanged: { editing in
                                            if editing { controller.beginLevelDrag() }
                                            else { controller.endLevelDrag() }
                                        })
                if !openedByKey && mirrored { back }
            }
            .frame(height: BrightnessCapsuleSlider.height)

            if let notice = controller.notice {
                status(notice, notice: true)
            } else if !controller.isAvailable {
                status(Self.unavailableText, notice: false)
            }
        }
        .padding(.vertical, BrightnessStripLayout.inset)
        .frame(width: BrightnessStripLayout.width)
        .fixedSize(horizontal: false, vertical: true)
        .edgeContentHeight(.brightness)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .onAppear { controller.beginInteraction() }
        .onDisappear { controller.endInteraction() }
    }

    private var back: some View {
        IslandHoverBackButton(destination: "brightness", action: onBack)
            .background { BrightnessSurface(opaque: opaque) }
    }

    @ViewBuilder private var extra: some View {
        if controller.supportsExtra {
            if !mirrored { divider }
            BrightnessExtraButton(isOn: controller.isExtraOn) {
                controller.setExtra(!controller.isExtraOn)
            }
            if mirrored { divider }
        }
    }

    private var divider: some View {
        Color.white.opacity(0.24).frame(width: 0.5, height: 11).accessibilityHidden(true)
    }

    private func status(_ text: String, notice: Bool) -> some View {
        Text(text)
            .font(.system(size: notice ? 10 : 11, weight: .medium))
            .foregroundStyle(notice ? Color(red: 1, green: 0.8, blue: 0.5) : .white)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 20)
            .background { BrightnessSurface(opaque: opaque) }
    }
}

private struct BrightnessSurface: View {
    let opaque: Bool
    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: [Color(white: 0.15), Color(white: 0.085)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .opacity(opaque ? 1 : 0.91)
            .overlay(Capsule(style: .circular).strokeBorder(.white.opacity(0.24), lineWidth: 0.6))
            .clipShape(Capsule(style: .circular))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .allowsHitTesting(false)
    }
}

private struct BrightnessExtraButton: View {
    let isOn: Bool
    let action: () -> Void
    @Environment(\.islandHoverNavigation) private var navigation
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let navigation, enabled {
                button.islandHoverHitTarget(bridge: navigation.bridge, id: .init(display: .extra),
                    context: navigation.context, action: action)
            } else { button }
        }
    }

    private var button: some View {
        Button(action: action) {
            Text("Extra")
        }
        .buttonStyle(BrightnessExtraStyle(isOn: isOn, focused: focused))
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.return) {
            guard enabled else { return .ignored }
            action()
            return .handled
        }
        .accessibilityLabel("Extra brightness")
        .accessibilityValue(isOn ? "On" : "Off")
        .help("Adds brightness on top of the current level. Uses more battery.")
    }
}

private struct BrightnessExtraStyle: ButtonStyle {
    let isOn: Bool
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(BrightnessExtraAppearance(isOn: isOn, hovered: hovered,
                pressed: configuration.isPressed || nativePressed, focused: focused, enabled: enabled))
            .onHover { hovered = enabled && $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: enabled && hovered)
    }
}

struct BrightnessExtraAppearance: ViewModifier {
    let isOn: Bool
    let hovered: Bool
    let pressed: Bool
    let focused: Bool
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let gold = Color(red: 1, green: 0.82, blue: 0.52)
    private var labelFont: Font {
        .system(size: 12, weight: enabled && focused ? .heavy : isOn ? .bold : .semibold)
    }

    private var tint: Color {
        if enabled && (hovered || pressed) {
            return isOn ? Color(red: 1, green: 0.93, blue: 0.76) : Color(red: 0.71, green: 0.86, blue: 1)
        }
        if enabled && focused {
            return isOn ? Color(red: 1, green: 0.76, blue: 0.37) : Color(red: 0.83, green: 0.92, blue: 1)
        }
        return isOn ? Self.gold : .white
    }

    func body(content: Content) -> some View {
        content
            .font(labelFont)
            .foregroundStyle(tint)
            .shadow(color: (isOn ? Self.gold : tint).opacity(enabled && hovered && !pressed ? 0.14 : 0), radius: 2.1)
            .overlay {
                BrightnessGlint(isOn: isOn, reduceMotion: reduceMotion)
                    .mask(Text("Extra").font(labelFont))
                    .allowsHitTesting(false)
            }
            .frame(width: 49, height: 24)
            .overlay(alignment: .bottom) {
                if isOn {
                    Capsule().fill(Self.gold).frame(width: 18, height: 1)
                        .shadow(color: Self.gold.opacity(0.4), radius: 2)
                        .padding(.bottom, 3)
                }
            }
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.42 : pressed ? 0.6 : 1)
    }
}

/// A single sweep across the letters, with no repeating timeline in the held state.
private struct BrightnessGlint: View {
    let isOn: Bool
    let reduceMotion: Bool
    @State private var passed = false
    var body: some View {
        GeometryReader { proxy in
            LinearGradient(colors: [.clear, Color(red: 1, green: 0.69, blue: 0.28),
                                    .white, Color(red: 1, green: 0.95, blue: 0.74), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .rotationEffect(.degrees(16))
                .offset(x: (passed ? 1.4 : -1.4) * proxy.size.width)
                .opacity(isOn && !reduceMotion ? 1 : 0)
                .onChange(of: isOn) { _, active in
                    // Reopening an already boosted display must not replay the sweep.
                    if active && !reduceMotion {
                        withAnimation(.easeInOut(duration: 0.92)) { passed = true }
                    } else {
                        passed = false
                    }
                }
        }
    }
}

/// The lock sits beside the level it holds; Extra remains a separate boost.
struct BrightnessHoldButton: View {
    let isOn: Bool
    let isEnabled: Bool
    let action: () -> Void
    @Environment(\.islandHoverNavigation) private var navigation
    @Environment(\.isEnabled) private var inheritedEnabled
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let navigation, isEnabled && inheritedEnabled {
                button.islandHoverHitTarget(bridge: navigation.bridge, id: .init(display: .hold),
                    context: navigation.context, action: action)
            } else { button }
        }
    }

    private var button: some View {
        Button(action: action) {
            Image(systemName: isOn ? "lock.fill" : "lock.open")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(BrightnessActionStyle(isHoldOn: isOn, focused: focused))
        .focused($focused)
        .disabled(!isEnabled)
        .onKeyPress(.return) {
            guard isEnabled && inheritedEnabled else { return .ignored }
            action()
            return .handled
        }
        .accessibilityLabel("Hold brightness")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint("While held, adjust with Whytap or unlock to use macOS controls.")
        .help(isOn ? "Brightness held. Adjust with Whytap or unlock to use macOS controls."
                   : "Hold this brightness against automatic changes. Uses more battery.")
    }
}

private struct BrightnessActionStyle: ButtonStyle {
    var isHoldOn = false
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(BrightnessHoldAppearance(isOn: isHoldOn, hovered: hovered,
                pressed: configuration.isPressed || nativePressed, focused: focused, enabled: enabled))
            .onHover { hovered = enabled && $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: enabled && hovered)
    }
}

struct BrightnessHoldAppearance: ViewModifier {
    let isOn: Bool
    let hovered: Bool
    let pressed: Bool
    let focused: Bool
    let enabled: Bool

    private var iconOpacity: Double {
        if !enabled { return 0.42 }
        if pressed { return 0.6 }
        return 1
    }

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isOn ? Color(red: 0.61, green: 0.82, blue: 1) : .white)
            .opacity(iconOpacity)
            .background(.white.opacity(!enabled ? 0 : pressed ? 0.22 : hovered ? 0.15 : 0), in: Capsule())
            .overlay {
                if enabled && focused { Capsule().strokeBorder(.white, lineWidth: 1.25) }
            }
            .focusEffectDisabled()
    }
}

/// Clicking or dragging anywhere on the track sets the backlight.
struct BrightnessCapsuleSlider: View {
    static let height: CGFloat = 24
    /// One brightness-key step.
    static let accessibilityStep = 1.0 / 16

    let level: Double
    let isEnabled: Bool
    let onChange: @MainActor (Double) -> Void
    var onEditingChanged: @MainActor (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragging = false
    @GestureState private var dragActive = false
    @Environment(\.isEnabled) private var inheritedEnabled
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @FocusState private var focused: Bool
    @State private var hovered = false
    private var enabled: Bool { isEnabled && inheritedEnabled }

    /// Keep the pointer mapping between the centers of the two round caps.
    static func level(atX x: CGFloat, width: CGFloat) -> Double {
        let span = width - height
        guard span > 0 else { return 0 }
        return ScreenBrightnessScale.clampedLevel(Double((x - height / 2) / span))
    }

    static func fillWidth(level: Double, width: CGFloat) -> CGFloat {
        height + max(0, width - height) * CGFloat(ScreenBrightnessScale.clampedLevel(level))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color(red: 0.41, green: 0.43, blue: 0.47).opacity(opaque ? 1 : 0.91))
                Capsule()
                    .fill(.white.opacity(enabled ? (dragging ? 0.86 : 0.98) : 0.4))
                    .frame(width: Self.fillWidth(level: level, width: width))
                Capsule(style: .circular).strokeBorder(.white.opacity(enabled && (hovered || dragging) ? 0.9 : 0.24),
                                       lineWidth: enabled && (hovered || dragging) ? 1.35 : 0.6)
            }
            // The fill follows the pointer directly while dragging.
            .animation(dragging || reduceMotion ? nil : .easeOut(duration: 0.15), value: level)
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragActive) { _, active, _ in active = true }
                    .onChanged { value in
                        if !dragging {
                            dragging = true
                            onEditingChanged(true)
                        }
                        onChange(Self.level(atX: value.location.x, width: width))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: Self.height)
        .overlay(Capsule(style: .circular).strokeBorder(.black.opacity(0.24), lineWidth: 0.55).allowsHitTesting(false))
        .clipShape(Capsule(style: .circular))
        .shadow(color: .black.opacity(0.23), radius: 3, y: 1)
        .opacity(enabled ? 1 : 0.6)
        .onHover { hovered = $0 }
        .allowsHitTesting(enabled)
        .disabled(!enabled)
        .focusable(enabled)
        .focused($focused)
        .focusEffectDisabled()
        .overlay {
            if enabled && focused {
                Capsule().stroke(.blue, lineWidth: 2).padding(-2).allowsHitTesting(false)
            }
        }
        .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, .upArrow], phases: .down) { press in
            let modifiers = press.modifiers.intersection([.control, .command, .option, .shift])
            let fine = modifiers == [.option, .shift]
            guard enabled, modifiers.isEmpty || fine else { return .ignored }
            let increase = press.key == .upArrow || press.key == .rightArrow
            onChange(BrightnessKeyStep.level(after: level, direction: increase ? .up : .down,
                                             step: fine ? .fine : .normal))
            return .handled
        }
        .onChange(of: dragActive) { _, active in
            // GestureState also resets when macOS cancels a drag without an onEnded.
            if !active, dragging {
                dragging = false
                onEditingChanged(false)
            }
        }
        .onDisappear {
            if dragging {
                dragging = false
                onEditingChanged(false)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Brightness")
        .accessibilityValue("\(Int((ScreenBrightnessScale.clampedLevel(level) * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(level + Self.accessibilityStep)
            case .decrement: onChange(level - Self.accessibilityStep)
            @unknown default: break
            }
        }
    }
}
