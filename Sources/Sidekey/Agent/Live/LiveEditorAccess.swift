import AppKit
import ApplicationServices

// WHY: .project-docs/decisions/2026-12-27-live-computer-use-reliability.md
// Electron can expose just its outer window until an accessibility client
// asks for web controls. One lease per share, with no changes to TCC or focus.
actor LiveEditorAccess {
    static let shared = LiveEditorAccess()
    private struct Lease {
        let app: AgentMacAccess.App
        let root: AXUIElement
        var shares: Set<UUID>
    }
    private var leases = [pid_t: Lease]()

    func begin(_ share: UUID, app: AgentMacAccess.App) -> Bool {
        guard !Task.isCancelled, app.launch != nil, let running = NSRunningApplication(processIdentifier: app.pid),
              running.isActive, AgentMacAccess.App(running) == app, let bundle = running.bundleURL,
              FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
        else { return false }
        if var lease = leases[app.pid], lease.app == app {
            lease.shares.insert(share)
            leases[app.pid] = lease
            return false
        }
        let root = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(root, 0.18)
        guard flag("AXManualAccessibility", root) == false, flag("AXEnhancedUserInterface", root) != true,
              !Task.isCancelled, running.isActive,
              AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success else { return false }
        leases[app.pid] = Lease(app: app, root: root, shares: [share])
        return true
    }

    func end(_ share: UUID) {
        for (pid, var lease) in leases where lease.shares.remove(share) != nil {
            if !lease.shares.isEmpty { leases[pid] = lease; continue }
            leases[pid] = nil
            guard AgentMacAccess.App(NSRunningApplication(processIdentifier: pid)) == lease.app,
                  flag("AXEnhancedUserInterface", lease.root) != true,
                  flag("AXManualAccessibility", lease.root) == true else { continue }
            _ = AXUIElementSetAttributeValue(lease.root, "AXManualAccessibility" as CFString, kCFBooleanFalse)
        }
    }

    private func flag(_ name: String, _ target: AXUIElement) -> Bool? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, name as CFString, &raw) == .success else { return nil }
        return raw as? Bool
    }
}
