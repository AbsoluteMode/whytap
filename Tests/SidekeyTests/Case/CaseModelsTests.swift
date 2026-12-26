import XCTest
@testable import Sidekey

final class CaseModelsTests: XCTestCase {
    func test_grants_are_optional_and_do_not_change_schema_or_project_scope() throws {
        let key = CaseKeyGrant(projectID: UUID(), secretID: UUID())
        var registration = CaseAppRegistration(id: UUID(), displayName: "Agent", identity: .builtInOpenCode,
                                               defaultMode: .approve, projectModes: [:], createdAt: .distantPast,
                                               allowedProjectIDs: [])
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let legacy = try encoder.encode(registration)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        XCTAssertNil(fields["allowlistedKeys"])
        XCTAssertNil(try decoder.decode(CaseAppRegistration.self, from: legacy).allowlistedKeys)

        registration.allowlistedKeys = [key]
        let bytes = try encoder.encode(registration)
        let fresh = try decoder.decode(CaseAppRegistration.self, from: bytes)
        XCTAssertEqual(fresh, registration)
        XCTAssertFalse(fresh.allows(projectID: key.projectID))
        let oldReader = try decoder.decode(OldPolicy.self, from: bytes)
        XCTAssertEqual(oldReader.allowedProjectIDs, [])
        XCTAssertEqual(oldReader.defaultMode, .approve)
        XCTAssertEqual(CaseVaultPayload.currentSchemaVersion, 3)
    }

    private struct OldPolicy: Decodable {
        let allowedProjectIDs: Set<UUID>?
        let defaultMode: CaseAccessMode
    }
}
