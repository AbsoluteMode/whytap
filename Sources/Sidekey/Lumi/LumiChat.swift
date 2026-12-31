import AppKit
import SwiftUI

/// A single still frame of the violet threads at every entry point. No audio
/// subscription or animation clock is needed for a resting chat icon.
struct LumiOrb: View {
    private static let art = Bundle.main.url(forResource: "Lumi", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        Circle().fill(Color(hexCSS: "#030305"))
            .overlay {
                if let art = Self.art {
                    Image(nsImage: art).resizable().interpolation(.high).scaledToFit().scaleEffect(1.32)
                } else {
                    Circle().strokeBorder(
                        AngularGradient(colors: [.purple, .pink, .indigo, .purple], center: .center), lineWidth: 2)
                }
            }
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
            .accessibilityHidden(true)
    }
}

private struct LumiMessageFrames: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

@MainActor
struct LumiChat: View {
    @ObservedObject var controller: LumiController
    let input: LumiTextView
    let side: IslandPosition
    @State private var atEnd = true
    @State private var ready = false
    @State private var frames: [UUID: CGRect] = [:]
    @State private var highlighted: UUID?
    @State private var hovered: UUID?
    @State private var inputHovered = false
    @State private var swept = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let accent = Color(hexCSS: "#D4BEFF")
    private let muted = Color(hexCSS: "#B3B3C1")
    private let surface = Color(hexCSS: "#24252B")
    var body: some View {
        VStack(alignment: .leading, spacing: LumiLayout.hintGap) {
            Button { controller.close() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                    EdgeCloseLabel.escape
                }
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 8).frame(height: LumiLayout.hintHeight)
                .background(Color(hexCSS: "#141519"), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.16), lineWidth: 0.7))
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Close Lumi chat").accessibilityHint("Escape")
            .buttonStyle(LumiButtonStyle(radius: 10))
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    LumiOrb().frame(width: 24, height: 24)
                    Text("Lumi").font(.system(size: 15, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity).frame(height: 46)
                Rectangle().fill(.white.opacity(0.11)).frame(height: 1)
                history
                if let error = controller.storageError {
                    Text(error).font(.system(size: 12)).foregroundStyle(muted).padding(.horizontal, 16)
                }
                composer
            }
            .background(LinearGradient(colors: [Color(hexCSS: "#1D1E24"), Color(hexCSS: "#0D0E11")],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay { border.allowsHitTesting(false) }
            .privacySensitive()
        }
        .foregroundStyle(Color.white)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en"))
        .onAppear {
            if !reduceMotion { withAnimation(.easeOut(duration: 0.82)) { swept = true } }
        }
    }

    private var border: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let horizontal = side == .left || side == .right
        let reverse = side == .right || side == .bottom
        let offset: CGFloat = (swept != reverse) ? 1.3 : -1.3
        return shape.strokeBorder(
            LinearGradient(colors: [Color(hexCSS: "#A38BFF"), .white.opacity(0.24), Color(hexCSS: "#DF9BDB")],
                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.9)
            .overlay {
                if !reduceMotion {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .purple, .white, .pink, .clear],
                                       startPoint: horizontal ? .leading : .top,
                                       endPoint: horizontal ? .trailing : .bottom)
                            .offset(x: horizontal ? offset * geo.size.width : 0,
                                    y: horizontal ? 0 : offset * geo.size.height)
                    }.mask(shape.strokeBorder(lineWidth: 1.6))
                }
            }
    }

    private var history: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                let messages = controller.conversation.messages
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { index, row in
                            let grouped = index > 0 && row.continues(messages[index - 1])
                            let hasNext = index + 1 < messages.count && messages[index + 1].continues(row)
                            VStack(spacing: 10) {
                                if index == 0 || row.date.timeIntervalSince(messages[index - 1].date) > 900 {
                                    Text(Self.timestamp(row.date)).font(.system(size: 11)).foregroundStyle(muted)
                                        .padding(.top, 5)
                                }
                                bubble(row, width: viewport.size.width, grouped: grouped, hasNext: hasNext)
                            }
                            .padding(.top, index == 0 ? 0 : (grouped ? 4 : 12))
                            .background(GeometryReader { geo in
                                Color.clear.preference(key: LumiMessageFrames.self,
                                    value: [row.id: geo.frame(in: .named("lumi-history"))])
                            })
                            .id(row.id)
                        }
                        if controller.thinking || controller.loading {
                            HStack(spacing: 7) {
                                ProgressView().controlSize(.small)
                                Text(controller.loading ? "Loading…" : "Lumi is typing…")
                                    .font(.system(size: 12)).foregroundStyle(muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 10)
                        }
                        Color.clear.frame(height: 1).id("latest")
                    }
                    .padding(.horizontal, 18).padding(.top, 8)
                }
                .coordinateSpace(name: "lumi-history")
                .scrollIndicators(.automatic)
                .onAppear { if !controller.loading { position(proxy) } }
                .onChange(of: controller.loading) { _, loading in if !loading { position(proxy) } }
                .onChange(of: controller.focusMessage) { _, target in
                    if let target { jump(target, proxy) }
                }
                .onChange(of: messages.last?.id) { _, _ in
                    guard ready, let last = messages.last else { return }
                    if last.author == .user || atEnd {
                        proxy.scrollTo("latest", anchor: .bottom)
                    }
                }
                .onPreferenceChange(LumiMessageFrames.self) { value in
                    frames = value
                    if let id = messages.last?.id {
                        atEnd = (value[id]?.maxY ?? .infinity) <= viewport.size.height + 4
                    }
                    if ready { reportVisible(value, height: viewport.size.height) }
                }
                .onChange(of: ready) { _, ready in
                    if ready { reportVisible(frames, height: viewport.size.height) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                    if ready, (note.object as? NSWindow) === input.window {
                        reportVisible(frames, height: viewport.size.height)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if ready, controller.unreadCount > 0, let first = controller.conversation.firstUnread {
                        let earlier = atEnd || (frames[first]?.maxY ?? 1) < 1
                        Button {
                            controller.reveal(first)
                            jump(first, proxy)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: earlier ? "arrow.up" : "arrow.down")
                                Text("\(controller.unreadCount) new")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(accent).padding(.horizontal, 12).padding(.vertical, 6)
                            .background(surface, in: Capsule())
                        }.buttonStyle(LumiButtonStyle(radius: 16))
                    }
                }
            }
        }
    }

    private func position(_ proxy: ScrollViewProxy) {
        let id = controller.focusMessage ?? controller.conversation.firstUnread
        if let id { jump(id, proxy) }
        else if let saved = controller.conversation.message(controller.scrollAnchor) {
            proxy.scrollTo(saved.id, anchor: .top)
        } else { proxy.scrollTo("latest", anchor: .bottom) }
        DispatchQueue.main.async { ready = true }
    }

    private func jump(_ id: UUID, _ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            proxy.scrollTo(id, anchor: .center)
            highlighted = id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                if highlighted == id { highlighted = nil }
            }
        }
    }

    private func reportVisible(_ rects: [UUID: CGRect], height: CGFloat) {
        if atEnd {
            controller.scrollAnchor = nil
        } else {
            controller.scrollAnchor = rects.filter { $0.value.maxY > 0 && $0.value.minY < height }
                .min { $0.value.minY < $1.value.minY }?.key
        }
        guard controller.unreadCount > 0 else { return }
        let visible = rects.compactMap { id, rect -> UUID? in
            let shown = min(height, rect.maxY) - max(0, rect.minY)
            return shown >= min(40, rect.height * 0.75) ? id : nil
        }
        controller.readVisible(Set(visible))
    }

    private static func timestamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = Calendar.current.isDateInToday(date) ? "'Today,' HH:mm" : "MMM d, HH:mm"
        return format.string(from: date)
    }

    private func bubble(_ row: LumiMessage, width: CGFloat, grouped: Bool, hasNext: Bool) -> some View {
        let own = row.author == .user
        let shape = UnevenRoundedRectangle(topLeadingRadius: grouped ? 5 : 16,
                                           bottomLeadingRadius: hasNext ? 5 : 16,
                                           bottomTrailingRadius: own ? 6 : 16, topTrailingRadius: 16)
        return VStack(alignment: .leading, spacing: 5) {
            if own, let parent = controller.conversation.message(row.replyTo) {
                Text(verbatim: parent.text).font(.system(size: 12)).foregroundStyle(muted).lineLimit(2)
                    .padding(.leading, 8).overlay(alignment: .leading) { accent.frame(width: 2) }
            }
            Text(verbatim: row.text).font(.system(size: 14)).lineSpacing(2)
                .foregroundStyle(row.author == .notice ? muted : .white)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(own ? Color(hexCSS: "#514276") : Color(hexCSS: "#292931"), in: shape)
        .overlay(shape.strokeBorder(highlighted == row.id ? accent : .white.opacity(hovered == row.id ? 0.36 : 0.08),
                                    lineWidth: 0.8).allowsHitTesting(false))
        .contentShape(shape)
        .onHover { inside in
            if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
        }
        .contextMenu { Button("Reply") { controller.reply(to: row.id) } }
        .accessibilityAction(named: "Reply") { controller.reply(to: row.id) }
        .frame(maxWidth: max(1, (width - 36) * 0.88), alignment: own ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
    }

    private var composer: some View {
        let field = RoundedRectangle(cornerRadius: 20, style: .circular)
        return VStack(alignment: .leading, spacing: 0) {
            if let parent = controller.conversation.message(controller.quote) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(parent.author == .user ? "Replying to yourself" : "Replying to Lumi").foregroundStyle(accent)
                        Text(verbatim: parent.text).lineLimit(1).foregroundStyle(muted)
                    }.padding(.leading, 8).overlay(alignment: .leading) { accent.frame(width: 2) }
                    Spacer(minLength: 5)
                    Button { controller.cancelReply() } label: {
                        Text("Cancel").padding(.horizontal, 6).padding(.vertical, 5)
                    }.buttonStyle(LumiButtonStyle(radius: 6))
                }.font(.system(size: 12)).padding(.horizontal, 14).padding(.top, 10)
            }
            HStack(alignment: .bottom, spacing: 6) {
                LumiInput(input: input, draft: controller.draft)
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                    .overlay(alignment: .leading) {
                        if controller.draft.isEmpty {
                            Text("Message Lumi").foregroundStyle(muted).font(.system(size: 14)).allowsHitTesting(false)
                        }
                    }
                    .padding(.vertical, 12).padding(.leading, 14)
                    .onHover { inputHovered = $0 }
                if !controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button { controller.send() } label: {
                        Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(hexCSS: "#20162C"))
                            .frame(width: 29, height: 29).background(accent, in: Circle())
                    }
                    .disabled(!controller.canSend).accessibilityLabel("Send message")
                    .buttonStyle(LumiButtonStyle(radius: 15)).padding(.bottom, 6)
                }
            }.padding(.trailing, 8)
            if controller.draft.utf8.count > 16_384 {
                Text("Please shorten your message.").font(.system(size: 12)).padding([.leading, .bottom], 12)
            }
        }
        .background(surface, in: field)
        .overlay(field.strokeBorder(.white.opacity(inputHovered ? 0.38 : 0.2), lineWidth: 1)
            .allowsHitTesting(false))
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 12)
    }
}

private struct LumiButtonStyle: ButtonStyle {
    let radius: CGFloat
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        let highlight = enabled && hovered && !configuration.isPressed
        configuration.label
            .contentShape(shape)
            .overlay(shape.fill(.white.opacity(highlight ? 0.16 : 0)).allowsHitTesting(false))
            .overlay(shape.strokeBorder(.white.opacity(enabled && focused ? 1 : 0), lineWidth: 2)
                .allowsHitTesting(false))
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
            .onHover { hovered = enabled && $0 }
            .onChange(of: enabled) { _, value in if !value { hovered = false } }
    }
}
