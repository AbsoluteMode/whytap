import Foundation

extension NativeAgentProvider {
    /// A Drop take can last longer than a whole turn. Do not charge a task
    /// for the time it waits for the user to finish dictating elsewhere.
    // WHY: .project-docs/decisions/2026-12-27-dictate-during-reply.md
    static func timeLimit(_ limit: Duration = .seconds(180), tick: Duration = .seconds(1),
                          paused: @MainActor () -> Bool) async throws {
        var left = limit
        while left > .zero {
            let start = ContinuousClock.now
            try await Task.sleep(for: min(left, tick))
            if await !paused() { left -= start.duration(to: .now) }
        }
        throw NativeAgentError.message("The agent reached its time limit. Try a smaller task.")
    }
}
