import SwiftUI

// WHY: .project-docs/decisions/2026-12-11-coding-sessions-in-todo.md
/// The user's coding sessions at the top of To-do, in the same row metrics as
/// a task: tool and folder, the session's name, what it waits for.
/// A click goes to that session.
struct CodingSessionRows: View {
    @ObservedObject var store: CodingSessionStore

    var body: some View {
        if store.enabled, !store.sessions.isEmpty {
            ForEach(store.sessions) { session in
                CodingSessionRow(session: session, store: store)
            }
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .accessibilityHidden(true)
        }
    }
}

private struct CodingSessionRow: View {
    let session: CodingSession
    @ObservedObject var store: CodingSessionStore
    @State private var hovering = false

    static func statusText(_ session: CodingSession) -> String {
        [session.state.label, session.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private var accent: Color {
        switch session.state {
        case .needsYou: Color(red: 0.96, green: 0.62, blue: 0.2)
        case .review: Color(red: 0.42, green: 0.78, blue: 0.5)
        case .done, .working: .white.opacity(0.68)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            Group {
                if session.state == .working {
                    ProgressView().controlSize(.mini).tint(.white)
                } else {
                    Circle().fill(accent).frame(width: 7, height: 7)
                }
            }
            .frame(width: 14, height: 18)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    TodoSourceIcon(source: session.tool.name, size: 13)
                    Text([session.tool.name, session.folder].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10.5, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.74))
                .frame(height: 18)
                Text(session.title)
                    .font(.system(size: 12)).lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.white.opacity(0.96))
                Text(Self.statusText(session))
                    .font(.system(size: 10.5, weight: session.state == .needsYou ? .medium : .regular))
                    .lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(accent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if session.state != .working {
                Button { store.dismiss(session) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .frame(width: 18, height: 18)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
                .help("Hide until its next turn")
                .accessibilityLabel("Hide \(session.title)")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(.white.opacity(hovering ? 0.14 : 0.035), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { store.activate(session) }
        .onHover { hovering = $0 }
        .help(session.link == nil ? "" : "Open in \(session.tool.name)")
        .contextMenu {
            if session.link != nil { Button("Open in \(session.tool.name)") { store.activate(session) } }
            if session.state != .working { Button("Hide") { store.dismiss(session) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(session.tool.name) session: \(session.title)")
        .accessibilityValue(Self.statusText(session))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.activate(session) }
    }
}

/// Settings → Features → To-do: the switch for showing coding sessions.
@MainActor
struct CodingSessionsSettingsSection: View {
    @ObservedObject var store: CodingSessionStore

    static let switchTitle = "Show my coding sessions"
    static let switchSubtitle = "Sessions you started in Claude Code (the desktop app) and Codex appear above your tasks: working, ready for review or waiting for you. A click opens that session."
    static let footnote = "Whytap reads only what those apps already keep on this Mac about a session: its name, folder, whether a turn is running and the one-line outcome of the last turn. It does not read the conversation, changes nothing there and sends nothing anywhere. Subagents, scheduled runs and sessions another session started are left out."

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: "Coding sessions")
            MacCard {
                MacRow(title: Self.switchTitle, subtitle: Self.switchSubtitle) {
                    MacSwitch(isOn: Binding(get: { store.enabled }, set: { store.setEnabled($0) }),
                              label: Self.switchTitle)
                }
            }
            Text(Self.footnote)
                .font(.system(size: 11.5))
                .foregroundStyle(MacSettingsTheme.text3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6).padding(.top, 7)
        }
        .padding(.bottom, 18)
    }
}
