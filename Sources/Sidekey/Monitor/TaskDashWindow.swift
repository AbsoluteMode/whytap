import SwiftUI
import WhytapCaseKit

extension DashLink {
    var taskID: UUID? {
        switch self {
        case .task(let id): id
        case .board(_, let id): id
        }
    }

    var boardID: String? {
        if case .board(let id, _) = self { return id }
        return nil
    }
}

/// Resolve by the exact task *and* attachment. A detached board must not
/// silently become a personal board when someone follows an old chat link.
enum DashContent: Equatable {
    case handoff(String, TodoHandoff)
    case board(String)
    case unavailable

    static func resolve(_ link: DashLink, task: PlannerTask?) -> Self {
        switch link {
        case .task(let id):
            guard let task, task.id == id, let handoff = task.handoff else { return .unavailable }
            return .handoff(task.title, handoff)
        case .board(let id, let taskID):
            if let taskID, task?.id != taskID || task?.dashID != id { return .unavailable }
            return .board(id)
        }
    }
}

@MainActor
final class DashSelection: ObservableObject {
    @Published var content: DashContent = .unavailable
}

struct LinkedDashDocument: View {
    @ObservedObject var selection: DashSelection
    @ObservedObject var store: MonitorStore
    let confirmServer: Bool
    let openServer: () -> Void
    let onHeight: (CGFloat) -> Void

    var body: some View {
        switch selection.content {
        case .handoff(let title, let handoff):
            TaskDashPage(title: title, handoff: handoff, onHeight: onHeight)
        case .board(let id):
            if confirmServer && id == MonitorStore.serverStatusID && store.serverStatusListed {
                // Links may arrive from any website. Polling configured servers
                // requires a separate user action in the app.
                VStack(spacing: 12) {
                    Text("Server status").font(.headline)
                    Button("Connect to configured servers", action: openServer)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DashDocument(store: store, id: id, onHeight: onHeight)
            }
        case .unavailable:
            ScrollView {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.slash").font(.title2)
                    Text("Task Dash unavailable").font(.headline)
                    Text("This task or attachment is no longer available on this Mac.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(20)
            }
            .onAppear { onHeight(180) }
        }
    }
}

/// Keep the plain-text instructions outside the author's HTML. The two
/// surfaces use separate documents with the same offline WebKit policy.
struct TaskDashPage: View {
    let title: String
    let handoff: TodoHandoff
    let onHeight: (CGFloat) -> Void
    @State private var report = false

    var body: some View {
        let hasReport = handoff.html != nil
        let showingReport = hasReport && report
        VStack(spacing: 0) {
            if hasReport {
                Picker("Task Dash", selection: $report) {
                    Text("Handoff").tag(false)
                    Text("Report").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
                .frame(height: 34)
            }
            DashWebView(html: showingReport ? handoff.html ?? "" : DashHandoffDocument.render(title: title, handoff: handoff)) {
                onHeight($0 + (hasReport ? 34 : 0))
            }
            .id(showingReport)
        }
        .onChange(of: hasReport) { _, available in
            if !available { report = false }
        }
    }
}
