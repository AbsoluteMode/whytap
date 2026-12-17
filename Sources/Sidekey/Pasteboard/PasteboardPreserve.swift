import AppKit
import Foundation

/// Shared by Drop, Agent selection capture, Shot and History. An empty
/// snapshot means an empty board. A nil snapshot means leave it untouched.
enum Pasteboard {
    /// A remote marker on *any* item protects *every* payload. Inspect only
    /// metadata until the entire generation is known to be local.
    // WHY: docs/decisions/2026-12-17-clipboard-and-drop-retry.md
    static func localItems(of pb: NSPasteboard) -> [NSPasteboardItem]? {
        let marker = ClipboardWatcher.ExclusionMarker.remoteClipboard.pasteboardType
        guard pb.types?.contains(marker) != true else { return nil }
        let items = pb.pasteboardItems ?? []
        guard !items.contains(where: { $0.types.contains(marker) }) else { return nil }
        return items
    }

    static func snapshot(of pb: NSPasteboard) -> PasteboardSnapshot? {
        let generation = pb.changeCount
        guard let items = localItems(of: pb), pb.changeCount == generation else { return nil }
        // An internal read of promised Drop text must not signal delivery.
        let saved = PromisedPasteboardPayload.asOwnRead { capture(items) }
        guard saved.items.count == items.count,
              !items.isEmpty || (pb.types ?? []).isEmpty,
              pb.changeCount == generation else { return nil }
        return saved
    }

    private static func capture(_ items: [NSPasteboardItem]) -> PasteboardSnapshot {
        var captured: [[String: Data]] = []
        for item in items {
            var entry: [String: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    entry[type.rawValue] = data
                }
            }
            if !entry.isEmpty {
                captured.append(entry)
            }
        }
        return PasteboardSnapshot(items: captured)
    }

    /// Rewrite `NSPasteboard.general` from a previously captured snapshot.
    /// Each entry becomes one `NSPasteboardItem` with every recorded
    /// (type, bytes) pair. Empty snapshots clear the pasteboard.
    static func restore(_ snapshot: PasteboardSnapshot) {
        restore(snapshot, into: NSPasteboard.general)
    }

    /// Restore a previously captured snapshot into the given pasteboard.
    /// Used by tests that drive the snapshot / restore round-trip
    /// against an isolated named pasteboard so `NSPasteboard.general` is
    /// never mutated. Production callers use the single-argument
    /// `restore(_:)`.
    static func restore(_ snapshot: PasteboardSnapshot, into pb: NSPasteboard) {
        pb.clearContents()
        guard !snapshot.items.isEmpty else { return }
        var items: [NSPasteboardItem] = []
        items.reserveCapacity(snapshot.items.count)
        for entry in snapshot.items {
            let item = NSPasteboardItem()
            for (rawType, data) in entry {
                item.setData(data, forType: NSPasteboard.PasteboardType(rawValue: rawType))
            }
            items.append(item)
        }
        pb.writeObjects(items)
    }
}
