import SwiftUI

struct IslandCaseHistoryNotice: View {
    var body: some View {
        Text("Case key in\nAI history")
            .font(.system(size: 10, weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(.orange)
            .minimumScaleFactor(0.85)
            .lineLimit(2)
            .accessibilityLabel("Case found a key in local AI history")
    }
}

struct IslandCaseHistoryButton: View {
    @ObservedObject var check: CaseHistoryCheck
    let action: () -> Void

    var body: some View {
        let found = !check.findings.isEmpty
        let label = found ? "Key found in AI history" : "Check AI history"
        Button(action: action) {
            Image(systemName: found ? "exclamationmark.shield.fill" : "shield")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(found ? .orange : IslandInk.color.opacity(0.88))
                .frame(width: 28, height: 28)
                .background(Circle().fill(IslandInk.color.opacity(0.10)))
                .contentShape(Circle())
        }
        .buttonStyle(CaseAccessButtonStyle(cornerRadius: 14))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("case.history.open")
    }
}

struct IslandCaseHistoryPanel: View {
    @ObservedObject var viewModel: CaseViewModel
    @ObservedObject var check: CaseHistoryCheck
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                IslandHoverBackButton(destination: "case:history", accessibilityLabel: "Back to keys", action: onBack)
                Text("AI history")
                    .font(.system(size: 12, weight: .semibold))
            }
            .frame(height: 26)
            Text("Warn me if a saved key appears in recent messages or command output. Checks run on this Mac while Case is unlocked.")
                .font(.system(size: 11))
                .foregroundStyle(IslandInk.color.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            ForEach(CaseHistorySource.allCases, id: \.self) { source in
                sourceButton(source)
            }
            if !check.findings.isEmpty {
                HStack {
                    Label("Found in local history", systemImage: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button(action: check.dismiss) {
                        Text("Dismiss")
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(CaseAccessButtonStyle())
                }
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(findings, id: \.self) { hit in
                            if let key = viewModel.historyKey(hit.key) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: key.name)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    Text(verbatim: "\(hit.source.title) · \(key.project)")
                                        .foregroundStyle(IslandInk.color.opacity(0.72))
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            } else {
                Text("Only the latest part of recent chats is checked. Short or common values are skipped.")
                    .font(.system(size: 10))
                    .foregroundStyle(IslandInk.color.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(IslandInk.color.opacity(0.94))
        .padding(.horizontal, IslandCaseVaultStyle.horizontalPadding)
        .padding(.vertical, IslandCaseVaultStyle.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var findings: [CaseHistoryCheck.Finding] {
        check.findings.sorted { ($0.source.rawValue, $0.key.uuidString) < ($1.source.rawValue, $1.key.uuidString) }
    }

    private func sourceButton(_ source: CaseHistorySource) -> some View {
        let on = check.sources.contains(source)
        return Button {
            viewModel.setHistoryCheck(!on, for: source)
        } label: {
            HStack(spacing: 7) {
                CaseAppBrandIcon(identity: (source == .codex ? CaseKnownClient.codex : .claudeCode).identity, size: 16,
                                 color: IslandInk.color)
                Text(source.title)
                Spacer(minLength: 0)
                Text(status(source))
                    .font(.system(size: 10))
                    .foregroundStyle(IslandInk.color.opacity(0.7))
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(on ? Color.accentColor : IslandInk.color.opacity(0.6))
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9).fill(IslandInk.color.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(CaseAccessButtonStyle(cornerRadius: 9))
        .help("~/" + source.folder + " · Up to 64 chats updated in the last 24 hours")
        .accessibilityLabel(source.title)
        .accessibilityValue(on ? "On, \(status(source))" : "Off")
        .accessibilityIdentifier("case.history." + source.rawValue)
    }

    private func status(_ source: CaseHistorySource) -> String {
        guard check.sources.contains(source) else { return "Off" }
        switch check.status[source] {
        case nil: return "Checking…"
        case .noKeys: return "No eligible keys"
        case .unavailable: return "History unavailable"
        case .waiting: return "Waiting for activity"
        case .watching: return "On"
        case .limited: return "Limited coverage"
        }
    }
}
