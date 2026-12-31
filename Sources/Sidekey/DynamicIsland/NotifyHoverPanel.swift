import AppKit
import SwiftUI

@MainActor
struct NotifyHoverPanel: View {
    @ObservedObject var hub: LocalNotificationHub
    @ObservedObject var supervisor: NotifyScriptSupervisor
    @ObservedObject var meetingNotifications: MeetingReadyNotifications
    @ObservedObject var taskNotifications: TaskStatusNotifications
    let onBack: () -> Void
    let showsBackButton: Bool
    @Environment(\.islandEdgeStyle) private var edge
    @State private var showsSources: Bool
    @State private var lumiEnabled = LumiController.shared.enabled
    private struct Removal: Identifiable { let id: String }
    @State private var pendingRemoval: Removal?
    @FocusState private var focusedEvent: String?
    @Environment(\.colorScheme) private var colorScheme

    init(hub: LocalNotificationHub? = nil, supervisor: NotifyScriptSupervisor? = nil,
         meetingNotifications: MeetingReadyNotifications? = nil, taskNotifications: TaskStatusNotifications? = nil,
         showsBackButton: Bool = true, showsSources: Bool = false, onBack: @escaping () -> Void) {
        _showsSources = State(initialValue: showsSources)
        self.hub = hub ?? .shared; self.supervisor = supervisor ?? .shared; self.onBack = onBack; self.showsBackButton = showsBackButton
        self.meetingNotifications = meetingNotifications ?? .shared
        self.taskNotifications = taskNotifications ?? .shared
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Group {
                    if showsBackButton {
                        IslandHoverBackButton(destination: "notify", action: onBack)
                    }
                    else { Color.clear.frame(height: 1) }
                }.frame(width: edge ? 32 : 68, alignment: .leading)
                Text("Notify").font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: edge ? .leading : .center)
                if !edge || showsSources || !hub.isHistoryEmpty {
                    Button {
                        if showsSources { NSWorkspace.shared.open(NotifyPaths.root) }
                        else { Task { await hub.clear() } }
                    } label: {
                        Group {
                            if showsSources { Image(systemName: "folder") }
                            else { Text("Clear All") }
                        }
                        .frame(minWidth: edge ? 30 : nil, minHeight: edge ? 24 : nil)
                        .padding(.horizontal, edge ? 5 : 0)
                        .contentShape(Rectangle())
                    }
                    .modifier(EdgeButton()).frame(width: 68, alignment: .trailing)
                    .disabled(!showsSources && hub.isHistoryEmpty)
                    .accessibilityLabel(showsSources ? "Open notification sources folder" : "Clear all notifications")
                    .help(showsSources ? "Open notification sources folder" : "Clear all notifications")
                }
            }
            .font(.system(size: 11, weight: .medium)).frame(height: 24)
            HStack(spacing: 2) {
                sectionButton("History", selected: !showsSources) { showsSources = false }
                sectionButton("Sources", selected: showsSources) { showsSources = true }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7).fill(IslandInk.plate(0.24)))


            if let error = hub.error ?? supervisor.error {
                Text(error).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(2)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    if showsSources {
                        HStack(spacing: 7) {
                            NotificationSourceIcon(glyph: .brandImage(name: "whytap"), tint: Color(hexCSS: "#785EFF"))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Meeting notes").font(.system(size: 11, weight: .semibold))
                                Text("When your notes are ready").font(.system(size: 9)).foregroundStyle(secondaryInk)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Toggle("Enable meeting notes notifications", isOn: $meetingNotifications.enabled)
                                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        }
                        .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(IslandInk.row))
                        HStack(spacing: 7) {
                            NotificationSourceIcon(glyph: .symbol(TaskStatusNotifications.logo),
                                                   tint: Color(hexCSS: TaskStatusNotifications.tint))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Tasks").font(.system(size: 11, weight: .semibold))
                                Text("Status changes while collapsed").font(.system(size: 9)).foregroundStyle(secondaryInk)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Toggle("Enable task status notifications", isOn: $taskNotifications.enabled)
                                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        }
                        .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(IslandInk.row))
                        if supervisor.sources.isEmpty {
                            empty("No other sources yet", detail: "Ask your agent to connect more notifications.")
                        }
                        ForEach(supervisor.sources) { source in sourceRow(source) }
                    } else {
                        if hub.isHistoryEmpty { empty("No notifications yet", detail: "Notifications from your sources appear here.") }
                        if !hub.caseEntries.isEmpty {
                            NotifyHistorySection(name: "Case", items: hub.caseEntries, row: caseRow,
                                                 onClear: hub.clearCaseNotifications)
                                .privacySensitive()
                        }
                        ForEach(NotifyHistoryGroup.grouped(hub.history)) { group in
                            NotifyHistorySection(name: group.name, items: group.events, row: historyRow) {
                                Task { await hub.clear(source: group.id) }
                            }
                        }
                    }
                }
                .padding(showsSources ? 0 : 4)
                .edgeContentHeight(.notifications, adding: (showsSources ? 87 : 79) + ((hub.error ?? supervisor.error) == nil ? 0 : 33))
            }
            .padding(showsSources ? 0 : -4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .padding(.horizontal, edge ? 2 : 0)
        // The island's window is dark; in Settings the panel follows the
        // window's appearance.
        .foregroundStyle(IslandInk.color)
        .task(id: hub.caseEntries.first?.id) { if !showsSources { hub.markCaseRead() } }
        .task(id: hub.history.first?.id) { if !showsSources { await hub.markRead() } }
        .onChange(of: showsSources) { _, value in if !value { Task { await hub.markRead() } } }
        .onReceive(LumiController.shared.$enabled) { lumiEnabled = $0 }
        .confirmRemoval("Remove this notification source?",
                        message: "Its script will stop. Notification history and script files will be kept.",
                        action: "Remove source", item: $pendingRemoval) { supervisor.remove(id: $0.id) }
    }
    private var secondaryInk: AnyShapeStyle {
        colorScheme == .light
            ? AnyShapeStyle(MacSettingsTheme.text2)
            : AnyShapeStyle(HierarchicalShapeStyle.secondary)
    }

    private func sectionButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        let unselectedInk = colorScheme == .light ? MacSettingsTheme.text2 : IslandInk.color.opacity(0.6)
        return Button(action: action) {
            Text(title).font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? IslandInk.color : unselectedInk)
                .frame(maxWidth: .infinity).frame(height: 23)
                .background(RoundedRectangle(cornerRadius: 5).fill(IslandInk.color.opacity(selected ? 0.14 : 0)))
                .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .modifier(EdgeButton(radius: 5))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func empty(_ title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "bell").font(.system(size: 24)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 12, weight: .semibold))
            Text(detail).font(.system(size: 11)).foregroundStyle(secondaryInk).multilineTextAlignment(.center)
        }.padding(.vertical, 14).frame(maxWidth: .infinity)
    }
    // A non-interactive, memory-only row without the regular copy menu.
    @ViewBuilder private func eventTime(_ date: Date) -> some View {
        if edge {
            // Keep the text column still as the event ages.
            Text(Calendar.current.isDateInToday(date)
                ? date.formatted(.dateTime.hour().minute())
                : date.formatted(.dateTime.day().month(.abbreviated)))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(secondaryInk)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .help(date.formatted(date: .complete, time: .standard))
        } else {
            Text(date, style: .relative).font(.system(size: 9)).foregroundStyle(secondaryInk)
                .lineLimit(1).frame(maxWidth: 48)
        }
    }

    private func caseRow(_ item: CaseHistoryNotice) -> some View {
        HStack(spacing: 8) {
            if let icon = item.source.icon {
                Image(nsImage: icon).resizable().renderingMode(.template).scaledToFit()
                    .foregroundStyle(IslandInk.color).frame(width: 19, height: 19).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(item.project) / \(item.name)")
                    .font(.system(size: 11, weight: .semibold)).lineLimit(2).truncationMode(.middle)
                Text("Detected in \(item.source.title) chat")
                    .font(.system(size: 10)).foregroundStyle(secondaryInk)
            }.frame(maxWidth: .infinity, alignment: .leading)
            eventTime(item.timestamp)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(IslandInk.row))
        .accessibilityElement(children: .combine)
        .privacySensitive()
    }

    /// A notification without a link or internal action is still text the
    /// user reads. On light Settings a disabled button dimmed it to 1.7:1, so
    /// there the row is static; the dark island keeps its dimmed inactive row.
    // WHY: .project-docs/decisions/2026-11-20-toolbox-system-background.md
    @ViewBuilder private func historyRow(_ event: LocalNotificationEvent) -> some View {
        Group {
            if event.dropHistoryID != nil {
                Button { hub.activate(event) } label: { historyRowLabel(event) }
                    .buttonStyle(SavedDropNoticeStyle(focused: focusedEvent == event.id))
                    .focused($focusedEvent, equals: event.id)
                    .focusEffectDisabled()
                    .onKeyPress(.return) {
                        guard focusedEvent == event.id else { return .ignored }
                        hub.activate(event)
                        return .handled
                    }
            } else if event.inputLanguageCode != nil {
                Button { hub.activate(event) } label: { historyRowLabel(event) }
                    .buttonStyle(ConfirmationButtonStyle(focused: focusedEvent == event.id, radius: 14))
                    .focused($focusedEvent, equals: event.id)
            } else if event.lumiMessageID != nil && !lumiEnabled {
                historyRowLabel(event).opacity(0.6)
            } else if event.canActivate || colorScheme == .dark {
                Button { hub.activate(event) } label: { historyRowLabel(event) }
                    .buttonStyle(IslandActionButtonStyle(radius: 10, ink: IslandInk.color))
                    .focused($focusedEvent, equals: event.id)
                    .disabled(!event.canActivate)
                    .opacity(event.canActivate ? 1 : 0.84)
            } else {
                historyRowLabel(event)
            }
        }
        .background {
            if event.inputLanguageCode == nil {
                RoundedRectangle(cornerRadius: 10).fill(IslandInk.row)
            }
        }
        .accessibilityElement(children: .combine)
        .privacySensitive(event.source == TaskStatusNotifications.sourceID)
        .accessibilityLabel("\(event.sourceName), \(event.title), \(TaskStatusNotifications.historyBody(event))")
        .accessibilityHint(event.dropHistoryID == nil ? "" : "Open saved dictation in History, Drop")
        .contextMenu { Button("Copy text") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(event.title + "\n" + TaskStatusNotifications.historyBody(event), forType: .string) } }
    }
    private func historyRowLabel(_ event: LocalNotificationEvent) -> some View {
        HStack(spacing: 8) {
            if event.lumiMessageID != nil {
                LumiOrb().frame(width: 22, height: 22)
            } else {
                NotificationSourceIcon(glyph: IslandNotificationPill.resolvedGlyph(for: event),
                                       tint: IslandNotificationPill.resolvedTint(for: event), size: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                if !event.body.isEmpty {
                    Text(TaskStatusNotifications.historyBody(event)).font(.system(size: 10)).foregroundStyle(secondaryInk).lineLimit(2)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            eventTime(event.timestamp)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }
    private func sourceRow(_ source: NotifySourceStatus) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "bell.badge").foregroundStyle(Color(hexCSS: source.script.tint ?? "#299FD6"))
            VStack(alignment: .leading, spacing: 2) {
                Text(source.script.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text(source.message).font(.system(size: 9)).foregroundStyle(secondaryInk).lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Toggle("Enabled", isOn: Binding(get: { source.script.enabled }, set: { supervisor.setEnabled($0, id: source.id) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .accessibilityLabel("Enable \(source.script.name)")
        }
        .padding(8).background(RoundedRectangle(cornerRadius: 10).fill(IslandInk.row))
        .contextMenu { Button("Remove source…", role: .destructive) { pendingRemoval = Removal(id: source.id) } }
    }
}

private struct SavedDropNoticeStyle: ButtonStyle {
    let focused: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let emphasized = enabled && (hovered || focused || configuration.isPressed)
        return configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor.opacity(emphasized ? 0.9 : 0), lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.55)
            .onHover { hovered = $0 }
    }
}
