import Foundation
import WhytapCaseKit
import XCTest
@testable import Sidekey

@MainActor
final class ConnectorReviewErrorTests: XCTestCase {
    private func fixture() -> SourcesController {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let box = InMemoryTokenStore.Box()
        let keys = ProviderKeyStore(makeStore: { InMemoryTokenStore(account: $0, box: box) })
        let controller = SourcesController(enabled: true, directory: directory, keys: keys, classifier: nil)
        addTeardownBlock { @MainActor in
            await controller.stopAll()
            try? FileManager.default.removeItem(at: directory)
        }
        controller.loadIfNeeded()
        return controller
    }

    private func propose(_ name: String, to controller: SourcesController) throws -> AgentConnectorProposal {
        let folder = controller.fileURL.deletingLastPathComponent().appendingPathComponent(name)
        let request = AppControlRequest("connector_propose", arguments: [
            "name": .string(name), "folder": .string(folder.path)
        ])
        let proposal = try XCTUnwrap(AgentConnectorProposal(request))
        controller.enqueueProposal(proposal)
        return proposal
    }

    func testMissingFolderOnlyReportsToItsReviewAndCanBeRetried() async throws {
        let controller = fixture()
        let first = try propose("First", to: controller)
        let second = try propose("Second", to: controller)
        var issues: [String] = []
        let failed = await controller.acceptProposal(first.id) { issues.append($0) }
        XCTAssertNil(failed)
        XCTAssertEqual(issues, ["That folder can’t be read."])
        XCTAssertNil(controller.error)
        XCTAssertEqual(Set(controller.proposals.map(\.id)), [first.id, second.id])

        for proposal in [second, first] {
            let folder = controller.fileURL.deletingLastPathComponent().appendingPathComponent(proposal.name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let added = await controller.acceptProposal(proposal.id) { XCTFail($0) }
            XCTAssertNotNil(added)
        }
        XCTAssertTrue(controller.proposals.isEmpty)
        XCTAssertEqual(controller.sources.count, 2)
    }

    func testDiscardedReviewDoesNotReuseOrClearAnUnrelatedManualError() async throws {
        let controller = fixture()
        let proposal = try propose("Discarded", to: controller)
        controller.dismissProposal(proposal.id)
        let result = await controller.add(proposal.draft)
        XCTAssertNil(result)
        XCTAssertEqual(controller.error, "That folder can’t be read.")
        let stale = await controller.acceptProposal(proposal.id) { XCTFail($0) }
        XCTAssertNil(stale)
        XCTAssertEqual(controller.error, "That folder can’t be read.")
        XCTAssertTrue(controller.sources.isEmpty)
        XCTAssertTrue(controller.proposals.isEmpty)
    }

    func testSaveFailureReachesCurrentReviewAndDoesNotRegisterTheFolder() async throws {
        let controller = fixture()
        let proposal = try propose("Available", to: controller)
        let folder = controller.fileURL.deletingLastPathComponent().appendingPathComponent(proposal.name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: controller.fileURL, withIntermediateDirectories: true)
        var issue: String?
        let failed = await controller.acceptProposal(proposal.id) { issue = $0 }
        XCTAssertNil(failed)
        XCTAssertEqual(issue, "Couldn’t save the connector list.")
        XCTAssertEqual(controller.proposals.map(\.id), [proposal.id])
        XCTAssertTrue(controller.sources.isEmpty)
    }
}
