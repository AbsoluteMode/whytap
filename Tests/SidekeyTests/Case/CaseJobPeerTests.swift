import Darwin
import WhytapCaseKit
import XCTest
@testable import Sidekey

final class CaseJobPeerTests: XCTestCase {
    private typealias Peer = (pid: pid_t, auditToken: audit_token_t)

    private final class Inspector: CaseProcessInspecting {
        var current: Peer?
        var trusted = true
        var lookups = 0
        var validations = 0

        func info(pid: pid_t) -> CaseProcessInfo? { nil }
        func peer(of socket: Int32) -> Peer? {
            lookups += 1
            return current
        }
        func isTrustedHelper(auditToken: audit_token_t, helperURL: URL) -> Bool {
            validations += 1
            return trusted
        }
    }

    private let inspector = Inspector()
    private let result = CaseBrokerResponse.jobRun(script: Data("fixture".utf8), environment: ["TEST": "fixture"])
    private let denied = CaseBrokerResponse.denied(reason: .untrustedHelper)
    private var peer: Peer {
        var token = audit_token_t()
        token.val.5 = 321
        token.val.7 = 23
        return (321, token)
    }

    private func answer(_ response: CaseBrokerResponse) -> CaseBrokerResponse {
        CaseBrokerServer.revalidated(response, socket: 8, peer: peer, inspector: inspector,
                                     helperURL: URL(fileURLWithPath: "/fixture/whytap"))
    }

    func testRevalidatesLiveCodeBeforeSendingJob() {
        inspector.current = peer
        XCTAssertEqual(answer(result), result)
        inspector.trusted = false
        XCTAssertEqual(answer(result), denied)
        XCTAssertEqual(inspector.validations, 2)
    }

    func testRejectsMissingPeerDifferentPIDOrReusedPID() {
        XCTAssertEqual(answer(result), denied)
        inspector.current = (322, peer.auditToken)
        XCTAssertEqual(answer(result), denied)
        var replaced = peer
        replaced.auditToken.val.7 += 1
        inspector.current = replaced
        XCTAssertEqual(answer(result), denied)
        XCTAssertEqual(inspector.validations, 0)
    }

    func testOtherRepliesSkipSecondSignatureLookup() {
        for response in [CaseBrokerResponse.keys([]), .jobSaved, denied, .runEnvironment([:])] {
            XCTAssertEqual(answer(response), response)
        }
        XCTAssertEqual(inspector.lookups, 0)
        XCTAssertEqual(inspector.validations, 0)
    }
}
