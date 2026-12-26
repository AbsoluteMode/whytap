import ImageIO
import SwiftUI

/// The reading pane stays put. Only the selected example advances, once.
struct WhatsNewShowcase: View {
    @ObservedObject var playback: WhatsNewPlayback
    let release: WhatsNewRelease
    let earlier: [WhatsNewRelease]
    let since: String?
    let onLink: (SettingsWindowTab) -> Void
    let onClose: () -> Void
    @Environment(\.colorScheme) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var dark: Bool { appearance == .dark }
    private var ink: Color { Color(white: dark ? 0.97 : 0.095) }
    private var paper: Color { Color(white: dark ? 0.12 : 0.993) }
    private var compact: Bool { playback.height < 594 }

    var body: some View {
        HStack(spacing: 0) {
            demonstration
            readingPane
        }
        .frame(width: WhatsNewPlayback.width, height: playback.height)
        .foregroundStyle(ink)
        .background(paper)
        .ignoresSafeArea()
    }

    private var demonstration: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 11) {
                Text(playback.story.title)
                    .font(.system(size: compact ? 30 : 34, weight: .semibold))
                    .tracking(-1.1).fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Text(playback.caption)
                    .font(.system(size: 15.5, weight: .medium))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            .padding(.horizontal, 28)
            .frame(height: compact ? 135 : 148, alignment: .topLeading)
            .padding(.top, compact ? 34 : 44)
            GeometryReader { proxy in
                WhatsNewIllustration(story: playback.story, step: playback.step, dark: dark)
                    .scaleEffect(min(1, proxy.size.height / 346), anchor: .trailing)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            transport.padding(.horizontal, 24).padding(.bottom, compact ? 13 : 19)
        }
        .frame(width: 394, height: playback.height)
        .foregroundStyle(.white)
        .background(WhatsNewBackdrop(dark: dark))
        .task(id: PlaybackID(story: playback.story, step: playback.step, paused: playback.paused, reduced: reduced)) {
            guard !reduced, !playback.paused, !playback.ended else { return }
            let delay = max(2000, playback.caption.count * 54)
            do {
                try await Task.sleep(for: .milliseconds(delay))
                try Task.checkCancellation()
                playback.advance()
            } catch { /* Selecting another item or pausing cancels this step. */ }
        }
    }

    private struct PlaybackID: Equatable {
        let story: WhatsNewStory
        let step: Int
        let paused: Bool
        let reduced: Bool
    }

    private var transport: some View {
        let title = playback.ended ? "Replay" : reduced ? "Next" : playback.paused ? "Play" : "Pause"
        let icon = playback.ended ? "arrow.counterclockwise" : reduced ? "chevron.right"
            : playback.paused ? "play.fill" : "pause.fill"
        return HStack(spacing: 2) {
            Button {
                playback.toggle(reduced: reduced)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                    Text(title).font(.system(size: 13, weight: .semibold))
                }.frame(width: 83, height: 30)
            }.accessibilityLabel(title)
            ForEach(playback.story.steps.indices, id: \.self) { i in
                Button { playback.seek(i) } label: {
                    Capsule().fill(.white.opacity(i <= playback.step ? 0.95 : 0.39))
                        .frame(height: i == playback.step ? 5 : 3)
                        .padding(.horizontal, 1).frame(maxWidth: .infinity).frame(height: 28)
                }
                .accessibilityLabel("Step \(i + 1). \(playback.story.steps[i])")
                .accessibilityAddTraits(i == playback.step ? .isSelected : [])
            }
            if !reduced {
                Button { playback.seek(playback.step + 1) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        .frame(width: 32, height: 30)
                }.accessibilityLabel("Next step").disabled(playback.ended)
            }
        }
        .buttonStyle(WhatsNewButton(tint: .white))
        .padding(.horizontal, 4).frame(height: 38)
        .background(Color(white: 0.06).opacity(0.78), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.24), lineWidth: 0.7))
    }

    private var readingPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("WHYTAP \(release.version)").font(.system(size: 11.5, weight: .semibold))
                    .tracking(1.2).foregroundStyle(ink.opacity(0.65))
                Text("What’s new").font(.system(size: 31, weight: .semibold)).tracking(-1.0)
                    .accessibilityAddTraits(.isHeader)
            }.padding(.leading, 15).frame(height: compact ? 64 : 72, alignment: .topLeading)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(release.items.indices, id: \.self) { i in
                            feature(i).id(i)
                        }
                        if !earlier.isEmpty { olderEntries.padding(.top, 14) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: playback.selection) { _, i in reader.scrollTo(i) }
            }
            HStack(spacing: 5) {
                arrow(previous: true)
                Text("\(playback.selection + 1) / \(release.items.count)")
                    .font(.system(size: 13.5, weight: .medium)).monospacedDigit()
                    .foregroundStyle(ink.opacity(0.7)).frame(width: 42)
                arrow(previous: false)
                Spacer()
                Button(action: onClose) {
                    Text("Got it").font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(paper).frame(width: 89, height: 33)
                }
                .buttonStyle(WhatsNewButton(tint: ink, primary: true))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.leading, 4).padding(.trailing, 12)
            .padding(.top, compact ? 8 : 12)
        }
        .padding(.top, compact ? 20 : 27).padding(.bottom, compact ? 17 : 26)
        .padding(.horizontal, 17).frame(width: 486)
    }

    private func feature(_ i: Int) -> some View {
        let selected = playback.selection == i
        let item = release.items[i]
        return Button { playback.select(i) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.system(size: 15.8, weight: .semibold)).tracking(-0.2)
                Text(item.body).font(.system(size: 14)).lineSpacing(1.3)
                    .foregroundStyle(ink.opacity(dark ? 0.8 : 0.74))
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 15).padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: compact ? min(84, (playback.height - 155) / 5) : 84, alignment: .leading)
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(ink).frame(width: 3).padding(.vertical, 17) }
            }
        }.buttonStyle(WhatsNewButton(tint: ink, selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Show example")
    }

    private func arrow(previous: Bool) -> some View {
        let destination = playback.selection + (previous ? -1 : 1)
        return Button { playback.select(destination) } label: {
            Image(systemName: previous ? "chevron.left" : "chevron.right")
                .font(.system(size: 14, weight: .semibold)).frame(width: 34, height: 34)
        }.buttonStyle(WhatsNewButton(tint: ink))
            .disabled(!release.items.indices.contains(destination))
            .accessibilityLabel(previous ? "Previous feature" : "Next feature")
    }

    private var olderEntries: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let since { Text("Since \(since)").font(.headline) }
            ForEach(earlier.indices, id: \.self) { i in
                Text(earlier[i].version).font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                WhatsNewReleaseCard(release: earlier[i], showsClip: false, playsVideo: false, onLink: onLink)
            }
        }
    }
}

private struct WhatsNewButton: ButtonStyle {
    let tint: Color
    var selected = false
    var primary = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && hover
        let fill = primary ? (configuration.isPressed ? 0.65 : active ? 0.84 : 1)
            : (configuration.isPressed ? 0.21 : (selected ? 0.1 : 0) + (active ? 0.075 : 0))
        configuration.label
            .contentShape(Rectangle())
            .background(tint.opacity(fill), in: RoundedRectangle(cornerRadius: selected ? 12 : 8))
            .overlay {
                if focused && enabled {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .opacity(enabled ? 1 : 0.33)
            .onHover { hover = $0 }
    }
}

/// Render the system's stock picture if installed. Never open the person's
/// desktop image, request a download or copy a wallpaper into the bundle.
private struct WhatsNewBackdrop: View {
    let dark: Bool
    private static let lightImage = picture(dark: false)
    private static let darkImage = picture(dark: true)

    private static func picture(dark: Bool) -> CGImage? {
        let url = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Sonoma.heic")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > (dark ? 1 : 0) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, dark ? 1 : 0, options)
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let picture = dark ? Self.darkImage : Self.lightImage {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: [.indigo, .blue, .teal, .green], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                LinearGradient(colors: [Color(red: 0.04, green: 0.09, blue: 0.24).opacity(0.62),
                                        .black.opacity(0.34), .black.opacity(0.025), .black.opacity(0.22)],
                               startPoint: .top, endPoint: .bottom)
            }.frame(width: proxy.size.width, height: proxy.size.height).clipped()
        }
    }
}
