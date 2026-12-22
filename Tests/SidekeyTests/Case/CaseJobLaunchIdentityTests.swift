import Darwin
import XCTest
@testable import Sidekey

final class CaseJobLaunchIdentityTests: XCTestCase {
    private let label = "com.example.nightly"
    private let helper = "/Applications/Whytap.app/Contents/Helpers/whytap"

    private var agent: [String: Any] {
        ["PID": NSNumber(value: 723), "Label": label, "LimitLoadToSessionType": "Aqua",
         "Program": helper, "ProgramArguments": [helper, "case", "job", "run", label]]
    }

    private var peer: proc_bsdinfo {
        var info = proc_bsdinfo()
        info.pbi_pid = 723
        info.pbi_ppid = 1
        info.pbi_uid = 501
        info.pbi_ruid = 501
        info.pbi_svuid = 501
        info.pbi_start_tvsec = 100
        info.pbi_start_tvusec = 345
        return info
    }

    private func accepts(_ record: [String: Any]?, before: proc_bsdinfo?, after: proc_bsdinfo?) -> Bool {
        var snapshots = [before, after].makeIterator()
        return CaseJobLaunchIdentity.verify(label: label, peerPID: 723, uid: 501, helperPath: helper,
                                            process: { snapshots.next() ?? nil }, job: { record })
    }

    func testRequiresLiveLaunchdRecordEvenWhenParentIsLaunchd() {
        XCTAssertTrue(accepts(agent, before: peer, after: peer))
        XCTAssertFalse(accepts(nil, before: peer, after: peer))
        for field in agent.keys {
            var record = agent
            record.removeValue(forKey: field)
            XCTAssertFalse(accepts(record, before: peer, after: peer), field)
        }
    }

    func testRejectsWrongDomainPIDLabelExecutableOrArguments() {
        let changes: [(String, Any)] = [
            ("LimitLoadToSessionType", "Background"), ("PID", 724), ("PID", "723"),
            ("Label", label.uppercased()), ("Program", "/bin/sh"),
            ("ProgramArguments", [helper, "case", "job", "run", "another"]),
            ("ProgramArguments", [helper, "case", "job", "run", label, "--extra"]),
            ("ProgramArguments", ["/tmp/copy", "case", "job", "run", label])
        ]
        for (field, value) in changes {
            var record = agent
            record[field] = value
            XCTAssertFalse(accepts(record, before: peer, after: peer), field)
        }
    }

    func testRejectsReplacedOrVanishedProcessAndOtherUsers() {
        XCTAssertFalse(accepts(agent, before: nil, after: peer))
        XCTAssertFalse(accepts(agent, before: peer, after: nil))
        let changes: [(inout proc_bsdinfo) -> Void] = [
            { $0.pbi_pid += 1 }, { $0.pbi_ppid += 1 }, { $0.pbi_uid += 1 },
            { $0.pbi_ruid += 1 }, { $0.pbi_svuid += 1 },
            { $0.pbi_flags = UInt32(PROC_FLAG_INEXIT) }, { $0.pbi_flags = UInt32(PROC_FLAG_TRACED) },
            { $0.pbi_start_tvsec += 1 }, { $0.pbi_start_tvusec += 1 }
        ]
        for change in changes {
            var changed = peer
            change(&changed)
            XCTAssertFalse(accepts(agent, before: changed, after: peer))
            XCTAssertFalse(accepts(agent, before: peer, after: changed))
        }
    }

    func testInvalidLabelAndSystemPIDsFailBeforeLookup() async {
        let invalid = await CaseJobLaunchIdentity.matches(label: "gui/501/example", peerPID: getpid())
        let launchd = await CaseJobLaunchIdentity.matches(label: label, peerPID: 1)
        XCTAssertFalse(invalid)
        XCTAssertFalse(launchd)
    }
}
