import Darwin
import Foundation
import ServiceManagement
import WhytapCaseKit
import os

// WHY: docs/decisions/2026-12-22-case-background-jobs.md
/// The broker has already authenticated the connected helper's audit token.
/// A parent of PID 1 alone also matches orphaned, manually started helpers.
struct CaseJobLaunchIdentity: Sendable {
    private static let queue = DispatchQueue(label: "com.rootwise.sidekey.case-job.lookup")

    static func matches(label: String, peerPID: pid_t) async -> Bool {
        guard peerPID > 1, CaseJobSpec.validLabel(label), !Task.isCancelled else { return false }
        // ServiceManagement is synchronous. Bound both the wait and the number
        // of threads a stalled launchd lookup can occupy.
        let deadline = DispatchTime.now() + .seconds(2)
        let result: Bool = await withCheckedContinuation { continuation in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: continuation)
            let finish: @Sendable (Bool) -> Void = { allowed in
                pending.withLock { $0.take() }?.resume(returning: allowed)
            }
            DispatchQueue.global().asyncAfter(deadline: deadline) { finish(false) }
            queue.async {
                guard DispatchTime.now() < deadline else { return finish(false) }
                finish(lookup(label: label, peerPID: peerPID))
            }
        }
        return result && !Task.isCancelled && DispatchTime.now() < deadline
    }

    private static func lookup(label: String, peerPID: pid_t) -> Bool {
        let uid = getuid()
        guard uid != 0, uid == geteuid(), let helper = CaseBuiltInAgentAccess.bundledHelperURL else { return false }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(peerPID, &path, UInt32(path.count)) > 0,
              String(validatingUTF8: path) == helper.path else { return false }
        return verify(label: label, peerPID: peerPID, uid: uid, helperPath: helper.path, process: {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard proc_pidinfo(peerPID, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return info
        }, job: {
            // This deprecated API still returns a structured launchd record.
            // Never fall back to parsing diagnostic text or trusting peer argv.
            SMJobCopyDictionary(kSMDomainUserLaunchd, label as CFString)?.takeRetainedValue() as? [String: Any]
        })
    }

    static func verify(label: String, peerPID: pid_t, uid: uid_t, helperPath: String,
                       process: () -> proc_bsdinfo?, job: () -> [String: Any]?) -> Bool {
        func owned(_ info: proc_bsdinfo) -> Bool {
            info.pbi_pid == UInt32(peerPID) && info.pbi_ppid == 1 &&
                info.pbi_uid == uid && info.pbi_ruid == uid && info.pbi_svuid == uid &&
                info.pbi_flags & UInt32(PROC_FLAG_INEXIT | PROC_FLAG_TRACED) == 0
        }

        // The per-user domain can also return Background jobs. Only an Aqua
        // agent directly running this bundle's exact entry point qualifies.
        guard peerPID > 1, let before = process(), owned(before), let record = job(),
              let registered = record["Label"] as? String, registered.utf8.elementsEqual(label.utf8),
              record["LimitLoadToSessionType"] as? String == "Aqua",
              record["PID"] as? pid_t == peerPID,
              record["Program"] as? String == helperPath,
              record["ProgramArguments"] as? [String] == [helperPath, "case", "job", "run", label],
              let after = process(), owned(after) else { return false }
        return before.pbi_start_tvsec == after.pbi_start_tvsec &&
            before.pbi_start_tvusec == after.pbi_start_tvusec
    }
}
