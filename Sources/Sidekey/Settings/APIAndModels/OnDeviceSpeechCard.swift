import SwiftUI

/// The speech controller owns its download and preparation across tab changes.
// WHY: .project-docs/decisions/2026-11-19-on-device-dictation.md
@MainActor
struct OnDeviceSpeechCard: View {
    @ObservedObject var viewModel: APIAndModelsViewModel
    @ObservedObject var model: OnDeviceSpeechModelController
    typealias Presentation = OnDeviceCardPresentation

    private var presentation: Presentation { Presentation(model.status, timeLeft: model.timeLeft) }

    var body: some View {
        OnDeviceModelCard(presentation: presentation) { actionButton }
            .task { await model.refresh() }
    }

    @ViewBuilder private var actionButton: some View {
        switch model.status {
        case .notDownloaded, .failed:
            MacButton(title: presentation.action, style: .primary, action: download)
        case .downloading:
            MacButton(title: presentation.action, action: remove)
        case .preparing, .ready:
            MacButton(title: presentation.action, style: .danger, action: remove)
        case .loadFailed:
            MacButton(title: presentation.action, style: .primary, action: prepare)
        }
    }

    private func download() {
        Task {
            if await model.download() { viewModel.onDeviceModelChanged() }
        }
    }

    private func prepare() {
        Task { await model.prepare() }
    }

    private func remove() {
        Task {
            if await model.remove() { viewModel.onDeviceModelChanged() }
        }
    }
}

/// Shared by the two independent downloads in API keys → On this Mac.
struct OnDeviceCardPresentation: Equatable {
    enum Stage { case notDownloaded, downloading, preparing, ready, failed, loadFailed }

    let stage: Stage
    let title: String
    let detail: String
    let action: String
    var fraction: Double? = nil
    var accessibilityValue = ""

    var symbol: String {
        switch stage {
        case .notDownloaded: return "laptopcomputer"
        case .downloading: return "arrow.down"
        case .preparing: return "cpu"
        case .ready: return "checkmark"
        case .failed, .loadFailed: return "exclamationmark.triangle"
        }
    }

    static func downloading(_ fraction: Double, name: String, size: String,
                            timeLeft: OnDeviceSpeechTimeLeft) -> Self {
        let starting = isStarting(fraction)
        return Self(
            stage: .downloading, title: "Downloading \(name)",
            detail: starting
                ? "Starting… \(size). You can leave this tab."
                : "\(percent(fraction))% of \(size) · \(OnDeviceSpeechProgressText.timeLeft(timeLeft))",
            action: "Cancel", fraction: fraction,
            accessibilityValue: starting
                ? "Starting"
                : "\(percent(fraction)) percent, \(OnDeviceSpeechProgressText.accessibilityTimeLeft(timeLeft))"
        )
    }

    static func percent(_ fraction: Double) -> Int {
        Int((min(1, max(0, fraction)) * 100).rounded(.down))
    }

    static func isStarting(_ fraction: Double) -> Bool { percent(fraction) == 0 }
}

extension OnDeviceCardPresentation {
    init(_ status: OnDeviceSpeechModelStatus, timeLeft: OnDeviceSpeechTimeLeft? = nil,
         model: OnDeviceSpeechModel = .parakeetTdtV3) {
        let left = timeLeft ?? .estimating
        switch status {
        case .notDownloaded:
            self.init(stage: .notDownloaded, title: "Dictate without a key",
                      detail: "Speech is recognized on this Mac: no account, and audio never leaves it. "
                          + "\(model.displayName), \(model.approximateSize).", action: "Download")
        case .downloading(let fraction):
            self = .downloading(fraction, name: model.displayName, size: model.approximateSize, timeLeft: left)
        case .preparing:
            self.init(stage: .preparing, title: "Preparing \(model.displayName)",
                      detail: "\(OnDeviceSpeechProgressText.timeLeft(left)). You can leave this tab.",
                      action: "Remove", fraction: 0,
                      accessibilityValue: OnDeviceSpeechProgressText.accessibilityTimeLeft(left))
        case .ready:
            self.init(stage: .ready, title: "\(model.displayName) is on this Mac",
                      detail: "Works offline. Choose On this Mac for Drop in Models.", action: "Remove")
        case .failed:
            self.init(stage: .failed, title: "The download didn't finish",
                      detail: "Check your connection and try again.", action: "Download")
        case .loadFailed:
            self.init(stage: .loadFailed, title: "\(model.displayName) didn't load",
                      detail: "Try again. If it keeps failing, remove the model and download it again.", action: "Try Again")
        }
    }
}

struct OnDeviceModelCard<Action: View>: View {
    let presentation: OnDeviceCardPresentation
    @ViewBuilder let actionButton: Action
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stage: OnDeviceCardPresentation.Stage { presentation.stage }
    private var fraction: Double? { presentation.fraction }
    private var barIsIndeterminate: Bool { OnDeviceCardPresentation.isStarting(fraction ?? 0) }

    private var tint: Color {
        switch stage {
        case .notDownloaded, .downloading, .preparing: return MacSettingsTheme.accent
        case .ready: return MacSettingsTheme.green
        case .failed, .loadFailed: return MacSettingsTheme.orange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                icon
                VStack(alignment: .leading, spacing: 3) {
                    Text(presentation.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MacSettingsTheme.text)
                    Text(presentation.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(MacSettingsTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 12)
                actionButton
            }
            if let fraction {
                OnDeviceDownloadBar(
                    fraction: fraction, starting: barIsIndeterminate, animated: !reduceMotion)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .accessibilityLabel(stage == .preparing ? "Preparation progress" : "Download progress")
                    .accessibilityValue(presentation.accessibilityValue)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(stage == .ready ? tint.opacity(0.45) : MacSettingsTheme.sep, lineWidth: stage == .ready ? 1 : 0.5)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: stage)
        .accessibilityElement(children: .contain)
    }

    private var icon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11)
                .fill(tint.opacity(0.13))
            symbol
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(tint)
        }
        .frame(width: 44, height: 44)
        .accessibilityHidden(true)
    }

    /// The symbol replaces itself between states; the arrow pulses while the
    /// download runs and the checkmark bounces once when it lands. With
    /// Reduce Motion the symbol only changes.
    @ViewBuilder private var symbol: some View {
        let image = Image(systemName: presentation.symbol)
        if reduceMotion {
            image
        } else {
            image
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, options: .repeating, isActive: stage == .downloading || stage == .preparing)
                .symbolEffect(.bounce, value: stage == .ready)
        }
    }
}

/// The download's progress: a bar that eases to each new fraction, with a
/// highlight travelling along the filled part so a slow download still looks
/// alive. While `starting` (no whole percent yet) there is no filled part to
/// show, so a tinted highlight travels the whole track instead of a dot
/// sitting at the left edge. With `animated` off it is a plain bar that
/// jumps to its value, empty while starting.
struct OnDeviceDownloadBar: View {
    let fraction: Double
    var starting = false
    var animated = true
    @State private var sweep = false

    var body: some View {
        GeometryReader { proxy in
            let width = starting ? 0 : max(6, proxy.size.width * min(1, max(0, fraction)))
            ZStack(alignment: .leading) {
                Capsule().fill(MacSettingsTheme.controlBg)
                    .overlay(alignment: .leading) {
                        if starting, animated {
                            Capsule()
                                .fill(LinearGradient(
                                    colors: [
                                        MacSettingsTheme.accent.opacity(0), MacSettingsTheme.accent,
                                        MacSettingsTheme.accent.opacity(0),
                                    ],
                                    startPoint: .leading, endPoint: .trailing))
                                .frame(width: 90)
                                .offset(x: sweep ? proxy.size.width : -90)
                        }
                    }
                    .clipShape(Capsule())
                Capsule()
                    .fill(MacSettingsTheme.accent)
                    .frame(width: width)
                    .overlay(alignment: .leading) {
                        if animated {
                            Capsule()
                                .fill(LinearGradient(
                                    colors: [.white.opacity(0), .white.opacity(0.55), .white.opacity(0)],
                                    startPoint: .leading, endPoint: .trailing))
                                .frame(width: 46)
                                .offset(x: sweep ? width : -46)
                        }
                    }
                    .clipShape(Capsule())
                    .animation(animated ? .easeOut(duration: 0.35) : nil, value: fraction)
            }
        }
        .frame(height: 5)
        .onAppear {
            guard animated else { return }
            withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) { sweep = true }
        }
    }
}
