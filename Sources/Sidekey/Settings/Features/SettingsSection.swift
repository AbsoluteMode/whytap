import SwiftUI

/// A heading for related settings that need a name beyond their row labels.
// WHY: .project-docs/decisions/2026-12-30-visible-settings.md
struct SettingsSection<Content: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacGroupTitle(title: title, trailing: detail)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}
