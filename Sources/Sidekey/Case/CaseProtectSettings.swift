import Combine
import Foundation

/// Local to this Mac. Settings can change this without creating or opening a vault.
@MainActor
final class CaseProtectSettings: ObservableObject {
    static let shared = CaseProtectSettings(defaults: .standard)
    static let key = "case.protect.enabled"

    private let defaults: UserDefaults?
    private let now: () -> Date
    private(set) var enabledSince: Date?
    var onChange: (() -> Void)?

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults?.set(isEnabled, forKey: Self.key)
            if isEnabled { enabledSince = now() }
            onChange?()
        }
    }

    init(defaults: UserDefaults?, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        isEnabled = defaults?.object(forKey: Self.key) as? Bool ?? true
    }
}
