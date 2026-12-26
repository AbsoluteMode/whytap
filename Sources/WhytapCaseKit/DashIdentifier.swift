import Foundation

/// Stable identifiers shared by Dash snapshots and task attachments.
/// An attachment may outlive its board. A task never holds a path or URL.
public enum DashIdentifier {
    public static let maxLength = 120
    public static func isValid(_ id: String) -> Bool {
        id.utf8.count <= maxLength && id.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]*\z"#,
                                               options: .regularExpression) != nil
    }

    static func validated(_ id: String) throws -> String {
        guard isValid(id) else {
            throw PlannerTodoFile.Failure("invalid_arguments", "Pass a Dash id of up to \(maxLength) ASCII letters, digits, dots, underscores or hyphens, starting with a letter or digit.")
        }
        return id
    }
}
