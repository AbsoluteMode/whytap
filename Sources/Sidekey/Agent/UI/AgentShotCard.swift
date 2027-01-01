import SwiftUI

/// Live only. Neither Agent History nor conversation JSON gets a bitmap or
/// a durable path to the original. The preview always uses flattened pixels.
// WHY: .project-docs/decisions/2026-12-26-agent-objects.md
@MainActor
struct AgentShotCard: View {
    @ObservedObject var workspace: AgentWorkspace
    let turn: String
    let width: CGFloat
    let maxHeight: CGFloat
    @State private var expanded = false
    @State private var job: Task<Void, Never>?
    @State private var feedback: String?
    @State private var failed = false

    var body: some View {
        if let preview = workspace.preview(for: turn) {
            let image = Image(decorative: preview.image, scale: 1)
            let shot = workspace.shots.first { $0.id == preview.id }
            VStack(spacing: 5) {
                ShotButton(title: "Enlarge screenshot", action: { expanded.toggle() }) {
                    image.resizable().scaledToFit()
                        .frame(width: max(1, width - 16), height: max(32, maxHeight - 43))
                        .background(Color.black.opacity(0.28))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                                .padding(5).background(.black.opacity(0.75), in: Circle()).padding(5)
                        }
                }
                .popover(isPresented: $expanded, arrowEdge: .bottom) {
                    let screen = IslandScreenResolver.currentVisibleFrame()
                    image.resizable().scaledToFit()
                        .frame(maxWidth: max(180, min(CGFloat(preview.image.width), screen.width * 0.7)),
                               maxHeight: max(120, min(CGFloat(preview.image.height), screen.height * 0.7)))
                        .accessibilityLabel("Edited screenshot")
                        .onExitCommand { expanded = false }
                }
                HStack(spacing: 4) {
                    action("Undo", "arrow.uturn.backward", preview: preview, operation: "undo", iconOnly: true)
                        .disabled(shot?.history.canUndo != true)
                    action("Redo", "arrow.uturn.forward", preview: preview, operation: "redo", iconOnly: true)
                        .disabled(shot?.history.canRedo != true)
                    Spacer(minLength: 2)
                    if let feedback {
                        Text(feedback).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(failed ? Color.orange : Color.white)
                            .lineLimit(1).minimumScaleFactor(0.9)
                            .accessibilityLabel(feedback)
                    }
                    if job != nil { ProgressView().controlSize(.small).tint(.white) }
                    action("Copy", "doc.on.doc", preview: preview, operation: "copy", iconOnly: width < 275)
                    action("Save", "arrow.down.to.line", preview: preview, operation: "downloads", iconOnly: width < 275)
                }
                .disabled(job != nil)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(width: width)
            .background(Color(white: 0.11).opacity(0.96), in: RoundedRectangle(cornerRadius: 11))
            .onDisappear { job?.cancel(); job = nil; expanded = false }
        }
    }

    private func action(_ title: String, _ symbol: String, preview: AgentShotPreview,
                        operation: String, iconOnly: Bool) -> some View {
        ShotButton(title: title, action: { run(operation, preview) }) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                if !iconOnly { Text(title) }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(minWidth: 18, minHeight: 26)
            .padding(.horizontal, 5)
        }
    }

    private func run(_ operation: String, _ preview: AgentShotPreview) {
        guard job == nil, let generation = workspace.currentGeneration(for: preview) else { return }
        failed = false
        feedback = nil
        job = Task { @MainActor in
            defer { job = nil }
            do {
                try Task.checkCancellation()
                guard workspace.currentGeneration(for: preview) == generation else { throw AgentWorkError.expired }
                if operation == "undo" || operation == "redo" {
                    try await workspace.revisePreview(preview, operation: operation)
                } else {
                    _ = try await workspace.exportShot(preview.id, revision: preview.revision,
                                                       to: operation, turn: generation)
                    feedback = operation == "copy" ? "Copied" : "Saved"
                }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                feedback = "Failed"
            }
            if let feedback {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                     userInfo: [.announcement: feedback, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }
}

@MainActor
private struct ShotButton<Content: View>: View {
    @Environment(\.islandAnswerHitBridge) private var bridge
    @Environment(\.isEnabled) private var enabled
    @State private var id = UUID()
    @FocusState private var focused: Bool
    let title: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        let button = Button(action: action, label: content)
            .buttonStyle(ShotButtonStyle(focused: focused))
            .focused($focused)
            .accessibilityLabel(title)
            .help(title)
        if let bridge, enabled {
            button.islandHoverHitTarget(bridge: bridge, id: .init(agentControl: id), context: "", action: action)
        } else {
            button
        }
    }
}

private struct ShotButtonStyle: ButtonStyle {
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = nativePressed || configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let isHot = enabled && (pressed || hovered)
        configuration.label
            .background(Color.white.opacity(isHot ? (pressed ? 0.24 : 0.13) : 0), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(focused && enabled ? 0.95 : isHot ? 0.64 : 0),
                                        lineWidth: focused ? 2 : 1))
            .opacity(enabled ? (pressed ? 0.78 : 1) : 0.38)
            .contentShape(shape)
            .onHover { hovered = enabled && $0 }
    }
}
