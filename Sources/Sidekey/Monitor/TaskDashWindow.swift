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
    let reviewTask: UUID?
    let planner: PlannerStore?
    let confirmServer: Bool
    let openServer: () -> Void
    let onHeight: (CGFloat) -> Void

    var body: some View {
        switch selection.content {
        case .handoff(let title, let handoff):
            if let reviewTask {
                FileReviewView(feedback: HandoffFeedback(taskID: reviewTask, snapshot: handoff,
                                                         planner: planner ?? .shared),
                               title: title, onHeight: onHeight)
                    .id(HandoffFeedback.identifier(handoff))
            }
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
                    Text("File unavailable").font(.headline)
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

/// A file and its review notes share one scroll surface. An author can
/// supply the entire file without any generated header or extra chrome.
struct TaskDashPage: View {
    let title: String
    let handoff: TodoHandoff
    let onHeight: (CGFloat) -> Void
    var onSelection: ((String) -> Void)? = nil

    var body: some View {
        if let html = handoff.html, !DashHandoffDocument.hasNotes(handoff) {
            DashWebView(html: html, onHeight: onHeight, onSelection: onSelection)
        } else {
            DashWebView(html: DashHandoffDocument.render(title: title, handoff: handoff),
                        leadingDocument: handoff.html, onHeight: onHeight, onSelection: onSelection)
        }
    }
}
