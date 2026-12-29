import SwiftUI

/// Worked examples never invoke an agent, open a browser or start recording.
struct AgentPractice: View {
    @State private var rewrite = false
    @State private var answered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Example request").font(.system(size: 13, weight: .semibold))
                Spacer()
                MacSegmented(items: [.init(value: false, label: "Find a file"), .init(value: true, label: "Rewrite")],
                             selection: $rewrite)
                    .frame(width: 208)
                    .accessibilityLabel("Example request")
                    .onChange(of: rewrite) { answered = false }
            }
            MacCard {
                MacRow(title: rewrite ? "Make “send me the file” more polite." : "Find my last invoice PDF.") {
                    MacButton(title: answered ? "Hide answer" : "View answer", style: answered ? .ghost : .primary) {
                        answered.toggle()
                    }
                }
                if answered {
                    MacRowSeparator()
                    MacRow(title: rewrite ? "Could you send me the file, please?" : "Invoice-December.pdf",
                           subtitle: rewrite ? "Example reply" : "Example · Documents / Invoices") {
                        Image(systemName: rewrite ? "text.quote" : "doc").foregroundStyle(MacSettingsTheme.accent)
                    } trailing: { EmptyView() }
                }
            }
        }
    }
}

struct GooglePractice: View {
    @State private var choice = 0
    @State private var previewing = false
    private let samples = ["weather in Lisbon tomorrow", "how to make cold brew", "Lisbon to Porto by train"]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Example search").font(.system(size: 13, weight: .semibold))
                Spacer()
                MacPopup(items: [.init(value: 0, label: "Weather"), .init(value: 1, label: "Recipe"),
                                 .init(value: 2, label: "Travel")], selection: $choice, showsFeedback: true)
                    .accessibilityLabel("Example search")
            }
            MacCard {
                VStack(alignment: .leading, spacing: 9) {
                    if previewing {
                        Label("Google Search · Preview", systemImage: "globe")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(MacSettingsTheme.text2)
                    }
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").foregroundStyle(MacSettingsTheme.text2)
                        Text(samples[choice]).font(.system(size: 14))
                        Spacer()
                        MacButton(title: previewing ? "Back" : "Preview") { previewing.toggle() }
                    }
                    .padding(.horizontal, 14).frame(minHeight: 46)
                    .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: previewing ? 23 : 9))
                    if previewing, let address = GoogleSearchURL.make(query: samples[choice]) {
                        Text(verbatim: address.absoluteString)
                            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    }
                    Text(previewing ? "A real search opens this address in your default browser." :
                            "This example stays on your Mac.")
                        .font(.system(size: 12)).foregroundStyle(MacSettingsTheme.text2)
                }.padding(16)
            }
        }
    }
}

struct MeetingPractice: View {
    private enum Phase { case idle, offer, recording, notes }
    @State private var phase = Phase.idle

    var body: some View {
        MacCard {
            MacRow(title: "Design review", subtitle: "Sample call · No audio is recorded") {
                Image(systemName: "person.2.fill").foregroundStyle(MacSettingsTheme.accent)
                    .font(.system(size: 20)).accessibilityHidden(true)
            } trailing: {
                switch phase {
                case .idle:
                    MacButton(title: "Try a call", style: .primary) { phase = .offer }
                case .offer:
                    HStack {
                        MacButton(title: "Skip") { phase = .idle }
                        MacButton(title: "Take notes", style: .primary) { phase = .recording }
                    }
                case .recording:
                    MacButton(title: "Finish sample") { phase = .notes }
                case .notes:
                    MacButton(title: "Try again") { phase = .idle }
                }
            }
            if phase != .idle {
                MacRowSeparator()
                switch phase {
                case .offer:
                    MacRow(title: "Let everyone know before you record.",
                           subtitle: "Choose Take notes when a call starts.") { EmptyView() }
                case .recording:
                    MacRow(title: "“Let’s test the new layout on Friday. I’ll invite the team.”",
                           subtitle: "Sample transcript") { EmptyView() }
                case .notes:
                    MacRow(title: "Friday · Test the new layout", subtitle: "Next step · Invite the team.") {
                        Text("Sample notes").foregroundStyle(MacSettingsTheme.text2)
                    }
                case .idle: EmptyView()
                }
            }
        }
    }
}
