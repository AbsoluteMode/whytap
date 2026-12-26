import SwiftUI
import WhytapCaseKit

/// The document is never in charge of focus, the recipient or the send action.
struct FileReviewView: View {
    @StateObject var feedback: HandoffFeedback
    let title: String
    let onHeight: (CGFloat) -> Void
    @State private var expanded = false
    @State private var selection = ""
    @State private var quote = ""
    @State private var text = ""
    @State private var pageHeight: CGFloat = 0
    @FocusState private var editing: Bool

    init(feedback: @autoclosure @escaping () -> HandoffFeedback, title: String,
         onHeight: @escaping (CGFloat) -> Void, expanded: Bool = false) {
        _feedback = StateObject(wrappedValue: feedback())
        self.title = title
        self.onHeight = onHeight
        _expanded = State(initialValue: expanded)
    }

    private var author: HandoffAuthor? { feedback.snapshot.author }
    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var count: Int { feedback.draft?.comments.count ?? 0 }
    private var pendingCount: Int { count + (hasText ? 1 : 0) }
    private var history: [HandoffBatch] { feedback.batches.filter { $0.state != .approved } }
    private var barHeight: CGFloat {
        guard expanded else { return 42 }
        return history.isEmpty ? 224 : 308
    }

    var body: some View {
        GeometryReader { size in
            VStack(spacing: 0) {
                TaskDashPage(title: title, handoff: feedback.snapshot, onHeight: { height in
                    pageHeight = height
                    onHeight(height + barHeight)
                }, onSelection: { value in
                    selection = value
                    if expanded && !value.isEmpty && !hasText { quote = value }
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 0) {
                    Divider()
                    toolbar
                    if expanded {
                        Divider()
                        panel
                    }
                }
                .background(.background)
                .frame(height: min(barHeight, max(42, size.size.height - (expanded ? 52 : 0))))
            }
        }
        .onChange(of: barHeight) { _, height in
            if pageHeight > 0 { onHeight(pageHeight + height) }
        }
        .onChange(of: expanded) { _, open in
            if open {
                if !selection.isEmpty && !hasText { quote = selection }
                editing = true
            }
        }
        .onDisappear {
            if hasText {
                let body = text, selected = quote, model = feedback
                Task { @MainActor in model.add(body, quote: selected, retainingVersion: true) }
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                Label {
                    Text(expanded ? "Hide comments" : selection.isEmpty ? "Comments" : "Comment on selection")
                        .lineLimit(1)
                } icon: {
                    Image(systemName: expanded ? "chevron.down" : "bubble.left")
                }
            }
            .buttonStyle(FileReviewButton(active: expanded || !selection.isEmpty))
            .help("Select text to quote it, or comment on the whole file.")
            if !expanded && count > 0 {
                Text(count == 1 ? "1 draft" : "\(count) drafts").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !expanded, count == 0, let batch = history.last {
                Text(status(batch)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let error = feedback.error, !expanded {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(error)
            }
            Button { feedback.toggleApproval() } label: {
                Label(feedback.approved ? "Approved" : "Approve",
                      systemImage: feedback.approved ? "checkmark.circle.fill" : "checkmark.circle")
                    .lineLimit(1)
            }
            .buttonStyle(FileReviewButton(active: feedback.approved))
            .help(feedback.approved ? "Undo approval for this version" : "Approve this version without closing the task")
        }
        .padding(.horizontal, 10)
        .frame(height: 41)
        .accessibilityElement(children: .contain)
    }

    private var panel: some View {
        GeometryReader { bounds in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if history.isEmpty {
                            Text("Select text in the file to quote it. Add several comments, then send them together.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(history) { batch in
                            entry(batch)
                        }
                        if let error = feedback.error {
                            Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        }
                        composer(narrow: bounds.size.width < 385)
                            .id("composer")
                    }
                    .font(.system(size: 13))
                    .padding(14)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: bounds.size.height,
                           alignment: .bottomLeading)
                }
                .onAppear { scroll.scrollTo("composer", anchor: .bottom) }
                .onChange(of: feedback.batches) { _, _ in scroll.scrollTo("composer", anchor: .bottom) }
                .onChange(of: quote) { _, _ in scroll.scrollTo("composer", anchor: .bottom) }
            }
        }
    }

    private func entry(_ batch: HandoffBatch) -> some View {
        let current = batch.revision == feedback.revision
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(current ? status(batch) : "Previous version · " + status(batch))
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if current && batch.state == .unavailable {
                    Button("Try again") { feedback.send(batch) }
                        .buttonStyle(FileReviewButton())
                        .help("No message was sent. Try this recipient again.")
                }
            }
            ForEach(batch.comments) { comment in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let source = comment.quote {
                            Text(verbatim: "“" + source + "”").foregroundStyle(.secondary).font(.caption)
                        }
                        Text(verbatim: comment.text)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    if batch.state == .draft || batch.state == .unavailable {
                        Button { feedback.remove(comment, in: batch) } label: {
                            Image(systemName: "trash").accessibilityLabel("Delete draft comment")
                        }
                        .buttonStyle(FileReviewButton())
                    }
                }
            }
            if let reply = batch.reply {
                Text(verbatim: reply)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .background(Color.accentColor.opacity(0.085), in: RoundedRectangle(cornerRadius: 9))
                    .textSelection(.enabled)
            }
            Divider()
        }
    }

    private func composer(narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !quote.isEmpty {
                HStack {
                    Text(verbatim: "“" + quote + "”").lineLimit(2).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button { quote = "" } label: {
                        Image(systemName: "xmark.circle.fill").accessibilityLabel("Remove quote")
                    }
                    .buttonStyle(FileReviewButton())
                }
            }
            TextField("Write a comment…", text: $text, axis: .vertical)
                .lineLimit(2...4)
                .focused($editing)
                .textFieldStyle(.plain)
                .padding(9)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9)
                    .stroke(editing ? Color.accentColor : Color.secondary.opacity(0.32), lineWidth: editing ? 1.5 : 0.8))
            let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5)) :
                AnyLayout(HStackLayout(spacing: 8))
            layout {
                if let author {
                    Label(author.destination, systemImage: "arrow.turn.up.right")
                        .help(author.provider == .inbox ? "Send to the private inbox for this file" :
                                author.displayName + " · " + author.sessionID.uuidString.lowercased())
                        .foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Text("Local drafts only. This file has no reply address.").foregroundStyle(.secondary)
                }
                if !narrow { Spacer(minLength: 0) }
                HStack(spacing: 6) {
                    Button("Add") { saveComment() }
                        .buttonStyle(FileReviewButton())
                        .disabled(!hasText)
                        .help("Save a draft without sending")
                    if author != nil {
                        Button {
                            if hasText && !saveComment() { return }
                            if let draft = feedback.draft { feedback.send(draft) }
                        } label: {
                            Label(pendingCount > 1 ? "Send \(pendingCount)" : "Send", systemImage: "paperplane.fill")
                        }
                        .buttonStyle(FileReviewButton(primary: true))
                        .disabled(pendingCount == 0 || feedback.pending)
                        .help("Send these comments together to the file’s author")
                    }
                }
            }
        }
    }

    @discardableResult private func saveComment() -> Bool {
        guard feedback.add(text, quote: quote) else { return false }
        text = ""
        quote = ""
        editing = true
        return true
    }

    private func status(_ batch: HandoffBatch) -> String {
        let name = batch.author?.displayName ?? "Author"
        switch batch.state {
        case .draft: return "Draft"
        case .sending: return feedback.isActive(batch.id) ? "Sending…" : "Delivery unconfirmed"
        case .unavailable: return "\(name) unavailable · Not sent"
        case .queued: return "Queued for \(name)"
        case .accepted: return "Sent to \(name)"
        case .uncertain: return "Delivery unconfirmed · Check the chat"
        case .replied: return "\(name) replied"
        case .approved: return "Approved"
        }
    }
}

private struct FileReviewButton: ButtonStyle {
    var active = false
    var primary = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let highlight = enabled && hover
        let pressed = enabled && configuration.isPressed
        let strength = primary ? 1 : pressed ? 0.27 : highlight ? 0.17 : active ? 0.11 : 0
        return configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(primary ? Color.white : active ? Color.accentColor : .primary)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(strength)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(enabled && focused ? Color.accentColor : .clear, lineWidth: 2))
            .brightness(primary && pressed ? -0.16 : primary && highlight ? 0.08 : 0)
            .opacity(enabled ? 1 : 0.38)
            .contentShape(Rectangle())
            .onHover { hover = $0 }
    }
}
