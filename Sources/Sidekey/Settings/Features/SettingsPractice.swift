import SwiftUI

/// Local examples live for the lifetime of a settings page. They neither
/// read personal content nor use the clipboard, models or an audio device.
struct SettingsPractice<Content: View>: View {
    let title: String
    var hint: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: title, trailing: hint)
            MacCard { content() }
        }
    }
}

struct HistoryPractice: View {
    static let items = [
        ("Sounds good, thank you.", "Dictation", "mic"),
        ("Meet at 3 PM", "Copied text", "doc.on.doc"),
        ("Whytap", "Copied text", "doc.on.doc"),
        ("Invoice-December.pdf", "Agent answer", AppFeature.agent.symbol)
    ]
    @State private var query = ""
    @State private var pasted = ""

    private var matches: [(String, String, String)] {
        Self.items.filter { query.isEmpty || $0.0.localizedStandardContains(query) || $0.1.localizedStandardContains(query) }
    }

    var body: some View {
        SettingsPractice(title: "Try pasting an item", hint: "Sample history") {
            SettingsTextInput(placeholder: "Search sample history", text: $query) {
                if let first = matches.first { pasted = first.0 }
            }
            .padding(12)
            if matches.isEmpty {
                Text("No matching items").foregroundStyle(MacSettingsTheme.text2).padding(.bottom, 14)
            }
            ForEach(matches, id: \.0) { item in
                MacRowSeparator()
                SettingsLink(title: item.0, symbol: item.2, detail: item.1) { pasted = item.0 }
                    .accessibilityHint("Paste into the sample message")
            }
            MacRowSeparator()
            MacRow(title: "Sample message") {
                Text(pasted.isEmpty ? "Choose an item above" : pasted)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(pasted.isEmpty ? MacSettingsTheme.text2 : MacSettingsTheme.accent)
            }
        }
    }
}

struct TaskPractice: View {
    private struct Item: Identifiable {
        let id = UUID()
        let title: String
        var complete = false
    }

    @State private var text = ""
    @State private var items = [Item(title: "Review meeting notes")]
    @FocusState private var focus: UUID?
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SettingsPractice(title: "Try a task", hint: "Practice only · Not saved") {
            HStack {
                SettingsTextInput(placeholder: "Add a sample task", text: $text, submit: add)
                MacButton(title: "Add", isEnabled: !trimmed.isEmpty, action: add)
            }
            .padding(12)
            ForEach($items) { $item in
                MacRowSeparator()
                Button { item.complete.toggle() } label: {
                    HStack {
                        Text(item.title).strikethrough(item.complete)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(item.complete ? MacSettingsTheme.text2 : MacSettingsTheme.text)
                        Spacer()
                        Image(systemName: item.complete ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17))
                            .foregroundStyle(item.complete ? MacSettingsTheme.accent : MacSettingsTheme.text2)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 42).contentShape(Rectangle())
                }
                .buttonStyle(MacButtonInteractionStyle(focused: focus == item.id))
                .focused($focus, equals: item.id)
                .accessibilityLabel(item.title)
                .accessibilityValue(item.complete ? "Completed" : "Incomplete")
            }
        }
    }

    private func add() {
        guard !trimmed.isEmpty else { return }
        items.insert(Item(title: trimmed), at: 0)
        text = ""
    }
}

struct BrightnessPractice: View {
    @State private var brightness = 0.68
    @State private var hovering = false
    @StateObject private var display = DisplayPickerViewModel()

    var body: some View {
        SettingsPractice(title: "Try the slider", hint: "Preview only") {
            VStack(spacing: 8) {
                ZStack {
                    LinearGradient(colors: [Color(red: 0.3, green: 0.29, blue: 0.75),
                                            Color(red: 0.48, green: 0.71, blue: 0.98),
                                            Color(red: 0.09, green: 0.15, blue: 0.4)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Color.black.opacity((1 - brightness) * 0.9)
                    Image(systemName: "sun.max.fill").foregroundStyle(.white)
                        .font(.system(size: 28)).opacity(0.25 + brightness * 0.75)
                        .shadow(color: .white.opacity(brightness), radius: 8)
                }
                .frame(height: 84).clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
                HStack {
                    Image(systemName: "sun.min").foregroundStyle(MacSettingsTheme.text2)
                    Slider(value: $brightness, in: 0...1)
                        .accessibilityLabel("Sample brightness")
                        .padding(.horizontal, 5)
                        .background(hovering ? MacSettingsTheme.hover : .clear, in: Capsule())
                        .onHover { hovering = $0 }
                    Text(brightness.formatted(.percent.precision(.fractionLength(0))))
                        .font(.system(size: 12).monospacedDigit()).frame(width: 42, alignment: .trailing)
                }
            }.padding(14)
        }
        MacCard {
            EdgeDisplayRow(displayPicker: display)
        }
    }
}

struct DashboardPractice: View {
    private let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private let counts = [10, 16, 12, 24, 18, 26, 22]
    @State private var selected = 3
    @FocusState private var focused: Int?

    var body: some View {
        SettingsPractice(title: "Example dashboard", hint: "Sample data") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Weekly sales").font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                        Text("\(counts.reduce(0, +)) orders").font(.system(size: 22, weight: .bold, design: .rounded))
                    }
                    Spacer()
                    Text("\(days[selected]) · \(counts[selected]) orders")
                        .font(.system(size: 13, weight: .medium))
                }
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(days.indices, id: \.self) { i in
                        Button { selected = i } label: {
                            VStack(spacing: 6) {
                                Spacer(minLength: 0)
                                Text("\(counts[i])")
                                UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                                    .fill(MacSettingsTheme.accent.opacity(selected == i ? 1 : 0.36))
                                    .frame(height: CGFloat(counts[i]) * 2.4)
                                    .padding(.horizontal, 10)
                                Text(days[i])
                            }
                            .font(.system(size: 12, weight: selected == i ? .bold : .regular))
                            .foregroundStyle(selected == i ? MacSettingsTheme.accent : MacSettingsTheme.text2)
                            .frame(maxWidth: .infinity).padding(.vertical, 6).contentShape(Rectangle())
                        }
                        .buttonStyle(MacButtonInteractionStyle(focused: focused == i))
                        .focused($focused, equals: i)
                        .accessibilityLabel("\(days[i]), \(counts[i]) orders")
                        .accessibilityAddTraits(selected == i ? .isSelected : [])
                    }
                }.frame(height: 118)
            }
            .padding(16)
        }
    }
}
