import SwiftUI

/// Each local model keeps its own controls and progress above the key
/// tiles. Only Use changes the selection. Downloads survive leaving the tab.
// WHY: .project-docs/decisions/2026-11-19-on-device-dictation.md
@MainActor
struct OnDeviceSpeechCard: View {
    @ObservedObject var viewModel: APIAndModelsViewModel
    @ObservedObject var model: OnDeviceSpeechModelController
    @State private var changingModel = false

    /// What the card shows for a status. Pure, so the copy is tested without
    /// a view.
    struct Presentation: Equatable {
        let symbol: String
        let title: String
        let detail: String
        let action: String
        let language: String
        let summary: String

        /// What the bar's VoiceOver value says.
        let accessibilityValue: String

        init(_ status: OnDeviceSpeechModelStatus, timeLeft: OnDeviceSpeechTimeLeft? = nil,
             model: OnDeviceSpeechModel = .current, upgrading: Bool = false, active: Bool = true) {
            language = model == .gigaAMV4 ? "RU" : "EN"
            let left = timeLeft ?? .estimating
            switch status {
            case .downloading(let fraction) where !Self.isStarting(fraction):
                accessibilityValue = "\(Self.percent(fraction)) percent, \(OnDeviceSpeechProgressText.accessibilityTimeLeft(left))"
            case .downloading:
                accessibilityValue = "Starting"
            case .preparing:
                accessibilityValue = OnDeviceSpeechProgressText.accessibilityTimeLeft(left)
            case .notDownloaded, .ready, .failed, .loadFailed:
                accessibilityValue = ""
            }
            switch status {
            case .notDownloaded:
                symbol = "laptopcomputer"
                title = "Dictate without a key"
                detail = "Speech is recognized on this Mac: no account, and audio never leaves it. "
                    + "\(model.displayName), \(model.approximateSize)."
                action = "Download"
                summary = "Works offline · \(model.approximateSize)"
            case .downloading(let fraction):
                symbol = "arrow.down"
                title = "Downloading \(model.displayName)"
                // Before the first percent the number says nothing, and "0%"
                // read as a stalled download.
                detail = Self.isStarting(fraction)
                    ? "Starting… \(model.approximateSize). You can leave this tab."
                    : "\(Self.percent(fraction))% of \(model.approximateSize) · \(OnDeviceSpeechProgressText.timeLeft(left))"
                action = "Cancel"
                summary = detail
            case .preparing:
                symbol = "cpu"
                title = "Preparing \(model.displayName)"
                // No progress signal exists: the time left is an estimate,
                // never a percentage.
                detail = "\(OnDeviceSpeechProgressText.timeLeft(left)). You can leave this tab."
                action = "Remove"
                summary = "Preparing · \(OnDeviceSpeechProgressText.timeLeft(left))"
            case .ready:
                symbol = "checkmark"
                title = "\(model.displayName) is on this Mac"
                if upgrading && model == .parakeetTdtV3 {
                    detail = "Updating to Parakeet Ultra in the background. You can keep dictating."
                    summary = "Updating to Parakeet Ultra…"
                } else {
                    detail = active ? "Works offline. Choose On this Mac for Drop in Models."
                        : "Use this model for all features set to On this Mac."
                    summary = model == .gigaAMV4 ? "Russian" : "English and other languages"
                }
                action = "Remove"
            case .failed:
                symbol = "exclamationmark.triangle"
                title = "The download didn't finish"
                detail = "Check your connection and try again."
                action = "Download"
                summary = "Download failed"
            case .loadFailed:
                symbol = "exclamationmark.triangle"
                title = "\(model.displayName) didn't load"
                detail = "Try again. If it keeps failing, remove the model and download it again."
                action = "Try Again"
                summary = "Couldn’t load model"
            }
        }

        static func percent(_ fraction: Double) -> Int {
            Int((min(1, max(0, fraction)) * 100).rounded(.down))
        }

        /// The download has no whole percent yet: the provider is being
        /// reached or the first bytes are arriving.
        static func isStarting(_ fraction: Double) -> Bool { percent(fraction) == 0 }
    }

    var body: some View {
        VStack(spacing: 5) {
            if let other = model.alternative {
                // Keep RU and EN in fixed positions when the controllers
                // exchange their stores after a successful switch.
                let russianActive = model.speechModel == .gigaAMV4
                row(russianActive ? model : other)
                Divider()
                row(russianActive ? other : model)
            } else {
                row(model)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(MacSettingsTheme.sep, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .task { await model.alternative?.inspect() }
        .task { await model.refresh() }
    }

    private func row(_ displayed: OnDeviceSpeechModelController) -> some View {
        ModelRow(active: model, model: displayed, changingModel: $changingModel,
                 onChange: viewModel.onDeviceModelChanged)
    }

    @MainActor
    private struct ModelRow: View {
        @ObservedObject var active: OnDeviceSpeechModelController
        @ObservedObject var model: OnDeviceSpeechModelController
        @Binding var changingModel: Bool
        let onChange: () -> Void
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var isActive: Bool { model === active }

        private var presentation: Presentation {
            Presentation(model.status, timeLeft: model.timeLeft, model: model.speechModel,
                         upgrading: model.upgradingLegacyModel, active: isActive)
        }

        private var tint: Color {
            switch model.status {
            case .notDownloaded, .downloading, .preparing: return MacSettingsTheme.accent
            case .ready: return isActive ? MacSettingsTheme.green : MacSettingsTheme.text2
            case .failed, .loadFailed: return MacSettingsTheme.orange
            }
        }

        private var progress: Double? {
            if case .downloading(let fraction) = model.status { return fraction }
            return model.status == .preparing ? 0 : nil
        }

        var body: some View {
            HStack(spacing: 10) {
                Text(presentation.language)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MacSettingsTheme.text)
                    .frame(width: 32, height: 22)
                    .background(MacSettingsTheme.controlBg, in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel(model.speechModel == .gigaAMV4 ? "Russian" : "English and other languages")
                Text(model.speechModel.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MacSettingsTheme.text)
                    .fixedSize()
                    .frame(minWidth: 116, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: presentation.symbol)
                            .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion && progress != nil)
                            .foregroundStyle(tint)
                            .accessibilityHidden(true)
                        Text(presentation.summary)
                            .foregroundStyle(MacSettingsTheme.text2)
                            .contentTransition(.numericText())
                    }
                    .font(.system(size: 12))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(presentation.title)
                    .accessibilityValue(presentation.detail)
                    .help(presentation.detail)
                    if let progress {
                        OnDeviceDownloadBar(fraction: progress,
                            starting: model.status == .preparing || Presentation.isStarting(progress),
                            animated: !reduceMotion)
                            .accessibilityLabel(model.status == .preparing ? "Preparation progress" : "Download progress")
                            .accessibilityValue(presentation.accessibilityValue)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                actions.fixedSize().disabled(changingModel)
            }
            .frame(minHeight: 26)
            .accessibilityElement(children: .contain)
        }

        private var actions: some View {
            HStack(spacing: 4) {
                switch model.status {
                case .notDownloaded, .failed:
                    MacButton(title: presentation.action, style: .primary, action: download)
                        .accessibilityLabel("Download \(model.speechModel.displayName)")
                case .downloading:
                    MacButton(title: presentation.action, action: remove)
                        .accessibilityLabel("Cancel \(model.speechModel.displayName) download")
                case .preparing, .ready, .loadFailed:
                    if model.status == .loadFailed {
                        MacButton(title: presentation.action, style: .primary, action: prepare)
                            .accessibilityLabel("Retry loading \(model.speechModel.displayName)")
                    } else if model.status == .ready {
                        if isActive {
                            Text("Active")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(MacSettingsTheme.green)
                                .padding(.horizontal, 8)
                                .accessibilityLabel("\(model.speechModel.displayName) is active")
                        } else {
                            MacButton(title: "Use", style: .primary, isEnabled: active.canActivateAlternative,
                                      action: activate)
                                .accessibilityLabel("Use \(model.speechModel.displayName)")
                                .accessibilityHint(presentation.detail)
                                .help(presentation.detail)
                        }
                    }
                    MacButton(title: "Remove", style: .danger, action: remove)
                        .accessibilityLabel("Remove \(model.speechModel.displayName)")
                }
            }
        }

        private func download() {
            Task {
                if await model.download(), isActive { onChange() }
            }
        }

        private func prepare() {
            Task { await model.prepare() }
        }

        private func remove() {
            let clearRoutes = isActive && OnDeviceSpeechModelController.filesInPlace(model.status)
            changingModel = true
            Task {
                defer { changingModel = false }
                if await model.remove(), clearRoutes { onChange() }
            }
        }

        private func activate() {
            let offerSetup = !OnDeviceSpeechModelController.filesInPlace(active.status)
            changingModel = true
            Task {
                defer { changingModel = false }
                if await active.activateAlternative(), offerSetup { onChange() }
            }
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
