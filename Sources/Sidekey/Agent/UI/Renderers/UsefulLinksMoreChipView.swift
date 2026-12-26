import AppKit
import SwiftUI

/// Page-down affordance shown below the three-row useful_links viewport
/// when the client has more links available below the fold.
struct UsefulLinksMoreChipView: View {
    let hiddenCount: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("+\(hiddenCount) more")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .contentShape(Rectangle())
        }
        .modifier(UsefulActionButton())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("+\(hiddenCount) more links")
        .accessibilityHint("Scrolls useful links down")
        .accessibilityAddTraits(.isButton)
    }
}
