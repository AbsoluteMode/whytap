import Foundation

/// VS Code's JSONL log starts with a snapshot. Later response updates
/// refer to request indices. Keep only the timestamps, for this read only.
struct CaseEditorHistory {
    private var timestamps: [Int: Any] = [:]
    private var count = 0

    mutating func visit(_ entry: [String: Any], emit: ([String: Any]) -> Void) {
        guard let kind = entry["kind"] as? Int else { return }
        let value = entry["v"]
        if kind == 0, let snapshot = value as? [String: Any] {
            replace(from: 0, with: snapshot["requests"], emit: emit)
            return
        }
        guard kind == 1 || kind == 2, let path = entry["k"] as? [Any],
              path.first as? String == "requests" else { return }
        if path.count == 1 {
            let start = kind == 1 ? 0 : (entry["i"] as? Int ?? count)
            replace(from: start, with: value, emit: emit)
            return
        }
        guard let index = path[1] as? Int, index >= 0, index < count else { return }
        if path.count == 2, let request = value as? [String: Any] {
            timestamps[index] = request["timestamp"]
            emit(request)
            return
        }
        guard path.count >= 3, let field = path[2] as? String else { return }
        if field == "timestamp" { timestamps[index] = value; return }
        guard let stamp = timestamps[index], let value else { return }
        switch field {
        case "response":
            if path.count == 3 || (path.count == 4 && path[3] is Int) ||
                (path.count == 5 && path[3] is Int && path[4] as? String == "value") {
                emit(["timestamp": stamp, "response": value as? [Any] ?? [value]])
            }
        case "message":
            if path.count == 3 { emit(["timestamp": stamp, "message": value]) }
            else if path.count == 4, path[3] as? String == "text" {
                emit(["timestamp": stamp, "message": ["text": value]])
            }
        default: break
        }
    }

    private mutating func replace(from start: Int, with value: Any?, emit: ([String: Any]) -> Void) {
        guard (0...count).contains(start) else { return }
        if start < count { timestamps = timestamps.filter { $0.key < start } }
        count = start
        for request in value as? [[String: Any]] ?? [] {
            guard !Task.isCancelled else { return }
            timestamps[count] = request["timestamp"]
            count += 1
            emit(request)
        }
    }
}
