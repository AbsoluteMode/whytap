import SwiftUI

/// The sample stays inside Settings. Only the explicit capture button
/// invokes the system capture flow. Full display is a double press.
struct CapturePractice: View {
    private enum Kind: String, CaseIterable { case area = "Area", full = "Full screen", scrolling = "Scrolling" }
    let context: FeatureScreenContext
    @State private var kind = Kind.area

    var body: some View {
        let available = SettingsPage.feature(.screenshots).problems(in: context.snapshot).isEmpty
        SettingsPractice(title: "Capture example") {
            VStack(spacing: 15) {
                MacSegmented(items: Kind.allCases.map { .init(value: $0, label: $0.rawValue) },
                             selection: $kind)
                    .frame(width: 342)
                    .accessibilityLabel("Capture example")
                HStack(spacing: 22) {
                    sample.accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(kind.rawValue).font(.system(size: 14, weight: .semibold))
                        switch kind {
                        case .area:
                            detail("Drag over what you need. Press Return to copy it.")
                        case .scrolling:
                            detail("Select an area, choose Scroll, then scroll inside the selection and click Done.")
                        case .full:
                            if let shortcut = context.environment.hotkeys.toolShortcuts[.screenshot] {
                                HotkeyHintView(contents: shortcut.contents, style: .keycaps, size: .compact)
                                detail("Press the shortcut twice to capture the entire display.")
                            } else {
                                detail("Set a shortcut above, then press it twice to capture the entire display.")
                            }
                        }
                        if kind != .full, available {
                            MacButton(title: "Select area", style: .primary, action: context.environment.openScreenshot)
                                .accessibilityLabel("Start a screen capture")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(16)
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(MacSettingsTheme.text2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var sample: some View {
        ZStack {
            LinearGradient(colors: [Color(hexCSS: "#2B497A"), Color(hexCSS: "#48889D")],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 6) {
                Text("Monday, 10 AM").font(.system(size: 11)).foregroundStyle(.secondary)
                Text("Project update").font(.system(size: 15, weight: .semibold))
                Text("Design review").font(.system(size: 12))
                if kind == .scrolling {
                    Divider().frame(width: 140)
                    Label("Next steps", systemImage: "arrow.down").font(.system(size: 12))
                }
            }
            .padding(12).frame(width: 194, alignment: .leading)
            .background(MacSettingsTheme.fieldBg, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                if kind == .area {
                    Rectangle().stroke(MacSettingsTheme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                        .padding(6)
                }
            }
        }
        .frame(maxWidth: .infinity).frame(height: 148)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            if kind == .full {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(.white, style: StrokeStyle(lineWidth: 1.5, dash: [4, 2])).padding(5)
            }
        }
    }
}
