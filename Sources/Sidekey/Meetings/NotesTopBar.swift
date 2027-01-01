import AppKit
import SwiftUI

/// The note editor uses the same navigation in Settings and its own window.
/// The note's title is already shown in the reader below this bar.
@MainActor
final class NotesTopBar: NSView {
    static let height = SettingsBackButton.height + 2 * SettingsBackButton.topInset

    var onBack: (() -> Void)?
    var onSelectTab: ((Int) -> Void)?  // 0 = Note, 1 = Transcribe

    private lazy var backButton = NSHostingView(rootView: makeBackButton(title: "Meetings"))
    private let segment = NSSegmentedControl(
        labels: ["Note", "Transcribe"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        backButton.translatesAutoresizingMaskIntoConstraints = false
        segment.target = self
        segment.action = #selector(segmentChanged)
        segment.selectedSegment = 0
        segment.translatesAutoresizingMaskIntoConstraints = false

        addSubview(backButton)
        addSubview(segment)

        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsBackButton.leadingInset),
            backButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            segment.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            segment.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("NotesTopBar is programmatic only.") }

    private func makeBackButton(title: String) -> SettingsBackButton {
        SettingsBackButton(title: title) { [weak self] in self?.onBack?() }
    }

    func configure(backTo page: MeetingListModel.Page, currentTab: Int, transcribeEnabled: Bool) {
        let title = page == .history ? "History" : "Meetings"
        if backButton.rootView.title != title {
            backButton.rootView = makeBackButton(title: title)
        }
        segment.selectedSegment = currentTab
        segment.setEnabled(true, forSegment: 0)
        segment.setEnabled(transcribeEnabled, forSegment: 1)
    }

    @objc private func segmentChanged() { onSelectTab?(segment.selectedSegment) }
}
