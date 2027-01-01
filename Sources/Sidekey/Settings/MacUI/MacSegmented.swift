import SwiftUI

/// Segmented control mirroring the mockup's `.mac-seg`. Generic over a Hashable value.
struct MacSegmented<Value: Hashable>: View {
    struct Item: Identifiable {
        let value: Value
        let label: String
        var id: Value { value }
    }

    let items: [Item]
    @Binding var selection: Value
    /// Values that are present but non-selectable (rendered dimmed, taps
    /// ignored). Default empty — every segment is enabled.
    var disabledValues: Set<Value> = []
    @FocusState private var focused: Value?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isSel = item.value == selection
                let isDisabled = disabledValues.contains(item.value)
                Button {
                    guard !isDisabled else { return }
                    selection = item.value
                } label: {
                    Text(item.label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(MacSettingsTheme.text)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MacButtonInteractionStyle(background: isSel ? MacSettingsTheme.segSel : .clear,
                                                        focused: focused == item.value, cornerRadius: 5.5))
                .focused($focused, equals: item.value)
                .accessibilityAddTraits(isSel ? .isSelected : [])
                .onMoveCommand { direction in
                    guard direction == .left || direction == .right else { return }
                    let enabled = items.filter { !disabledValues.contains($0.value) }
                    guard let current = enabled.firstIndex(where: { $0.value == item.value }) else { return }
                    let next = (current + (direction == .left ? -1 : 1) + enabled.count) % enabled.count
                    focused = enabled[next].value
                    selection = enabled[next].value
                }
                .disabled(isDisabled)
                .opacity(isDisabled ? 0.38 : 1)
            }
        }
        .padding(2)
        .background(MacSettingsTheme.segBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
