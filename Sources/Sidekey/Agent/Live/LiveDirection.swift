import Foundation

// WHY: .project-docs/decisions/2026-12-26-agent-live.md
/// A local brake works even while the model is still planning. The model
/// handles the meaning of ordinary follow-ups together with the tool results.
enum LiveDirection {
    static func isPause(_ text: String) -> Bool {
        switch AgentLiveSession.normalized(text) {
        case "нет", "погоди", "подожди", "постой", "пауза", "отмена", "отмени", "отмени действие", "отбой",
             "не надо", "не отправляй", "не нажимай", "не сохраняй", "не делай этого",
             "пока не отправляй", "не отправляй пока", "не отправляй это", "не надо отправлять",
             "no", "wait", "pause", "hold on", "cancel", "cancel that", "never mind", "don t send",
             "don t send it", "do not send", "do not send it": true
        default: false
        }
    }

    /// A pause word that also answers a question. "Wait" never does.
    static func isRefusal(_ text: String) -> Bool {
        guard isPause(text) else { return false }
        switch AgentLiveSession.normalized(text) {
        case "погоди", "подожди", "постой", "пауза", "wait", "pause", "hold on": return false
        default: return true
        }
    }

    static func isBrake(_ text: String) -> Bool {
        let line = AgentLiveSession.normalized(text)
        if isPause(line) { return true }
        let first = line.split(separator: " ").first
        switch first {
        case "нет", "стоп", "постой", "остановись", "погоди", "подожди", "отмени", "отмена",
             "stop", "pause", "wait", "cancel", "no", "actually": return true
        default:
            return ["не отправ", "не нажим", "не делай", "не сохраня", "не надо", "не туда",
                    "не тому", "не так", "не кликай", "don t ", "do not ", "hold on"].contains { line.hasPrefix($0) }
        }
    }
}
