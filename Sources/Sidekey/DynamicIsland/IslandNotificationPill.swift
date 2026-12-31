import AppKit
import SwiftUI

enum NotificationCountdown {
    /// Fraction of time REMAINING, in [0, 1]. 1.0 = full time left, 0.0 = expired.
    static func progress(now: Date, deadline: Date, duration: TimeInterval) -> Double {
        guard duration > 0 else { return 0 }
        let remaining = deadline.timeIntervalSince(now)
        return min(1, max(0, remaining / duration))
    }
    /// Whole seconds remaining, clamped at 0.
    static func remaining(now: Date, deadline: Date) -> Int {
        max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
    }
}

/// Notification pill next to Edge. Icon + title + body
/// with a draining tint wash countdown. Dark surfaces only (project theme).
struct IslandNotificationPill: View {
    let event: LocalNotificationEvent
    let deadline: Date
    var isTask = false
    let duration: TimeInterval
    var onTap: () -> Void = {}
    var onHoverChanged: (Bool) -> Void = { _ in }
    var side: IslandPosition = .right
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pressed = false

    /// Effective Island lifetime: payload override, else the config default.
    static func resolvedDuration(for event: LocalNotificationEvent) -> TimeInterval {
        event.resolvedDuration
    }

    /// Effective accent: payload hex override, else the source's accent.
    static func resolvedTint(for event: LocalNotificationEvent) -> Color {
        if let hex = event.customTint, !hex.isEmpty { return Color(hexCSS: hex) }
        return Color(hexCSS: "#299FD6")
    }

    /// Resolve at display time so archived built-in cards also get the app icon.
    @MainActor
    static func resolvedGlyph(
        for event: LocalNotificationEvent,
        imageExists: (String) -> Bool
    ) -> LogoGlyph {
        let logo = event.customLogo ?? (event.source.hasPrefix("builtin.") ? "whytap" : nil)
        return NotifyLogoStore.resolve(logo: logo, source: event.sourceName, imageExists: imageExists)
    }

    /// Convenience overload for production call-sites (uses real bundle lookup).
    @MainActor
    static func resolvedGlyph(for event: LocalNotificationEvent) -> LogoGlyph {
        resolvedGlyph(for: event, imageExists: NotifyLogoStore.imageExists)
    }

    static let pillHeight: CGFloat = 32
    static let hoverScale: CGFloat = 1.03
    /// Reserve the whole enlarged surface, including its antialiasing pixel.
    static var panelLeadingOverflow: CGFloat { ceil(pillMaxWidth * (hoverScale - 1)) + 1 }
    static var panelBottomOverflow: CGFloat { ceil(pillHeight * (hoverScale - 1)) + 1 }
    static func panelInsets(side: IslandPosition) -> EdgeInsets {
        let anchor = side.surfaceAnchor
        let dx = panelLeadingOverflow
        let dy = panelBottomOverflow
        return EdgeInsets(top: dy * anchor.y, leading: dx * anchor.x,
                          bottom: dy * (1 - anchor.y), trailing: dx * (1 - anchor.x))
    }

    static func panelFrame(around pill: CGRect, side: IslandPosition) -> CGRect {
        let insets = panelInsets(side: side)
        return CGRect(x: pill.minX - insets.leading, y: pill.minY - insets.bottom,
                      width: pill.width + insets.leading + insets.trailing,
                      height: pill.height + insets.top + insets.bottom)
    }
    // WHY: .project-docs/decisions/2026-10-20-notification-cards-and-sounds.md
    static let cornerRadius: CGFloat = 12

    // Pill content geometry (kept in sync with the `HStack`/padding below).
    private static let iconSize: CGFloat = 22
    private static let contentSpacing: CGFloat = 7
    private static let leadingPadding: CGFloat = 10
    private static let trailingPadding: CGFloat = 12
    static let pillMaxWidth: CGFloat = 292
    static let textColumnMaxWidth = pillMaxWidth - leadingPadding - iconSize - contentSpacing - trailingPadding

    /// Measure the same SwiftUI text, icon and padding before replacing a
    /// card. Measuring a live transitioning view can return its old width.
    @MainActor
    static func fittedWidth(for event: LocalNotificationEvent, isTask: Bool) -> CGFloat {
        let view = Self(event: event, deadline: .now, isTask: isTask, duration: event.resolvedDuration)
        let host = NSHostingView(rootView: view.content(progress: 1, hovered: false))
        return min(pillMaxWidth, ceil(host.fittingSize.width))
    }

    /// Hover holds both the visual countdown and the coordinator's real timer.
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 12.0)) { context in
            // Freeze the draining wash while hovered: the displayed
            // progress stops advancing so the bar holds its position
            // under the cursor. `frozenProgress` is captured in `.onHover`
            // at the instant hover begins; the `?? liveProgress` fallback
            // just guards the (unreachable) case where `hovering` is true
            // before a sample was stored.
            let liveProgress = NotificationCountdown.progress(
                now: context.date, deadline: deadline, duration: duration)
            let progress = hovering ? (frozenProgress ?? liveProgress) : liveProgress
            content(progress: progress, hovered: hovering, reduceMotion: reduceMotion)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering)
            .onHover { isHovering in
                // Capture the wash position at the moment hover begins so
                // it can be held steady; clear on exit so the live drain
                // resumes from wherever the deadline now is.
                if isHovering {
                    frozenProgress = liveProgress
                } else {
                    frozenProgress = nil
                }
                hovering = isHovering
                onHoverChanged(isHovering)
            }
            .onTapGesture { onTap() }
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($pressed) { _, value, _ in value = true })
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(event.sourceName), \(event.title), \(event.body)")
            .accessibilityHint(event.dropHistoryID == nil ? "" : "Open saved dictation in History, Drop")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
        }
    }

    /// Shared native content lets offscreen checks exercise the actual hover state.
    func content(progress: Double, hovered: Bool, reduceMotion: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        return HStack(spacing: Self.contentSpacing) {
            if event.lumiMessageID != nil {
                LumiOrb().frame(width: Self.iconSize, height: Self.iconSize)
            } else if !isTask {
                NotificationSourceIcon(glyph: Self.resolvedGlyph(for: event), tint: Self.resolvedTint(for: event), size: Self.iconSize)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(event.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(event.compactBody ?? event.body)
                    .font(.system(size: 9.5, weight: .medium))
                    .minimumScaleFactor(event.compactBody == nil ? 1 : 0.9)
                    .underline(event.dropHistoryID != nil && hovered)
                    .foregroundStyle(.white.opacity(event.dropHistoryID == nil ? 0.68 : 0.86))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: Self.textColumnMaxWidth + (isTask ? Self.iconSize + Self.contentSpacing : 0),
                   alignment: .leading)
            .privacySensitive(isTask)
        }
        .padding(.leading, Self.leadingPadding)
        .padding(.trailing, Self.trailingPadding)
        .frame(height: Self.pillHeight)
        .fixedSize(horizontal: true, vertical: false)
        .background {
            if !isTask { wash(progress: progress).clipShape(shape) }
        }
        .background {
            if event.inputLanguageCode != nil {
                ConfirmationSurface(radius: Self.cornerRadius, lit: hovered, pressed: pressed)
            } else {
                EdgePanelSurface(radius: Self.cornerRadius)
                    .background(IslandVisualEffectBackground().clipShape(shape))
            }
        }
        .contentShape(shape)
        .scaleEffect(hovered && !reduceMotion ? Self.hoverScale : 1, anchor: side.surfaceAnchor)
        .brightness(pressed ? 0.12 : hovered ? 0.06 : 0)
    }

    /// GeometryReader reports layout bounds, before scaleEffect. The hosting
    /// view must accept clicks in the transformed area while the card is grown.
    static func visualFrame(for layout: CGRect, hovered: Bool, reduceMotion: Bool,
                            side: IslandPosition) -> CGRect {
        let scale = hovered && !reduceMotion ? hoverScale : 1
        let anchor = side.surfaceAnchor
        return CGRect(x: layout.minX - layout.width * (scale - 1) * anchor.x,
                      y: layout.minY - layout.height * (scale - 1) * anchor.y,
                      width: layout.width * scale, height: layout.height * scale)
    }

    /// Wash position captured at hover-start, held steady while hovered.
    @State private var frozenProgress: Double?

    /// Draining countdown wash: a full-height tint anchored to the leading
    /// edge whose width = total * progress. As progress falls 1 -> 0 the
    /// trailing edge retreats toward the leading side (drains right -> left).
    @ViewBuilder
    private func wash(progress: Double) -> some View {
        let tint = Self.resolvedTint(for: event)
        GeometryReader { geo in
            LinearGradient(
                stops: [
                    .init(color: tint.opacity(0.35), location: 0.0),
                    .init(color: tint.opacity(0.22), location: 0.62),
                    .init(color: tint.opacity(0.0),  location: 1.0),
                ],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: geo.size.width * progress)
        }
    }


}

@MainActor
struct NotificationSourceIcon: View {
    let glyph: LogoGlyph
    var tint: Color
    var size: CGFloat = 22
    var imageLoader: (String) -> NSImage?

    /// For the pill: explicit glyph (supports payload `customLogo` override).
    init(glyph: LogoGlyph, tint: Color, size: CGFloat = 22,
         imageLoader: ((String) -> NSImage?)? = nil) {
        self.glyph = glyph
        self.tint = tint
        self.size = size
        self.imageLoader = imageLoader ?? { NotifyLogoStore.image(named: $0) }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [tint.opacity(0.95), tint.opacity(0.78)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            )
            .overlay(glyphView)
            .frame(width: size, height: size)
    }

    @ViewBuilder
    private var glyphView: some View {
        Group {
            switch glyph {
            case .brandImage(let name):
                if let image = imageLoader(name) {
                    Image(nsImage: image).resizable()
                        .renderingMode(name == "whytap" ? .original : .template).scaledToFit()
                } else {
                    Image(systemName: name == "whytap" ? "waveform" : "bell.fill")
                        .font(.system(size: size * 0.5, weight: .semibold))
                }
            case .symbol(let symbol):
                Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold))
            case .initial(let ch):
                Text(String(ch)).font(.system(size: size * 0.5, weight: .bold))
            }
        }
        .foregroundStyle(.white)
        .frame(width: glyph == .brandImage(name: "whytap") ? size : size * 0.56,
               height: glyph == .brandImage(name: "whytap") ? size : size * 0.56)
    }
}
