import SwiftUI

struct IslandPlacementControl: View {
    @Binding var selection: IslandPlacement
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: IslandPlacement?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(IslandPlacement.allCases, id: \.self) { mode in
                let selected = mode == selection
                Button { selection = mode } label: {
                    HStack(spacing: 7) {
                        display(mode)
                            .foregroundStyle(selected
                                ? (scheme == .dark ? .white : MacSettingsTheme.accent)
                                : MacSettingsTheme.text2)
                        Text(mode.rawValue)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? MacSettingsTheme.text : MacSettingsTheme.text2)
                    }
                    .frame(width: 94, height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MacButtonInteractionStyle(highlight: MacSettingsTheme.accent,
                                                       focused: focus == mode, cornerRadius: 8))
                .focused($focus, equals: mode)
                .focusEffectDisabled()
                .accessibilityLabel(mode.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(alignment: selection == .edge ? .trailing : .leading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MacSettingsTheme.segSel)
                .shadow(color: .black.opacity(0.13), radius: 2, y: 1)
                .frame(width: 94)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection)
        .padding(3)
        .background(MacSettingsTheme.segBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .opacity(enabled ? 1 : 0.45)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
            guard enabled else { return .ignored }
            selection = key.key == .leftArrow ? .notch : .edge
            focus = selection
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Island position")
    }

    private func display(_ mode: IslandPlacement) -> some View {
        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .strokeBorder(lineWidth: 1.4)
            .frame(width: 22, height: 16)
            .overlay(alignment: mode == .notch ? .top : .trailing) {
                if mode == .notch {
                    UnevenRoundedRectangle(bottomLeadingRadius: 2, bottomTrailingRadius: 2)
                        .frame(width: 10, height: 4.5)
                } else {
                    Circle().strokeBorder(lineWidth: 2.5).frame(width: 10, height: 10)
                        .offset(x: 4).clipped()
                }
            }
            .accessibilityHidden(true)
    }
}
