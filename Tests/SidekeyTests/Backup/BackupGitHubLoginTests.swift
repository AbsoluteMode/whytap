import XCTest
@testable import Sidekey

/// Where "Connect GitHub" looks for GitHub CLI. A Mac without Homebrew or
/// administrator rights has it in the user's own `~/.local/bin`.
final class BackupGitHubLoginTests: XCTestCase {
    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("whytap-gh-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".local/bin"), withIntermediateDirectories: true)
        return home
    }

    /// Only files under the temporary home count, so the result does not
    /// depend on what is installed on the machine that runs the test.
    private func executable(under home: URL) -> (String) -> Bool {
        { $0.hasPrefix(home.path) && FileManager.default.isExecutableFile(atPath: $0) }
    }

    func testFindsGitHubCLIInstalledInTheUsersLocalBin() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let gh = home.appendingPathComponent(".local/bin/gh")
        try Data("#!/bin/sh\n".utf8).write(to: gh)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)

        XCTAssertEqual(
            BackupGitHubLogin.cliPath(home: home.path, isExecutable: executable(under: home)),
            gh.path
        )
    }

    /// A file that is there but cannot be run is not a GitHub CLI.
    func testIgnoresAFileThatCannotBeRun() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let gh = home.appendingPathComponent(".local/bin/gh")
        try Data("not a program".utf8).write(to: gh)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: gh.path)

        XCTAssertNil(BackupGitHubLogin.cliPath(home: home.path, isExecutable: executable(under: home)))
    }

    func testReportsNothingWhenGitHubCLIIsNotInstalled() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        XCTAssertNil(BackupGitHubLogin.cliPath(home: home.path, isExecutable: executable(under: home)))
        XCTAssertNil(BackupGitHubLogin.cliPath(home: "", isExecutable: { _ in false }))
    }

    /// Homebrew's copy wins over the user's own, Apple silicon first, as
    /// before this folder was added.
    func testPrefersHomebrewOverTheUsersLocalBin() {
        let everywhere: (String) -> Bool = { _ in true }
        XCTAssertEqual(BackupGitHubLogin.cliPath(home: "/Users/someone", isExecutable: everywhere), "/opt/homebrew/bin/gh")

        let noAppleSiliconBrew: (String) -> Bool = { $0 != "/opt/homebrew/bin/gh" }
        XCTAssertEqual(BackupGitHubLogin.cliPath(home: "/Users/someone", isExecutable: noAppleSiliconBrew), "/usr/local/bin/gh")

        let onlyLocal: (String) -> Bool = { $0 == "/Users/someone/.local/bin/gh" }
        XCTAssertEqual(BackupGitHubLogin.cliPath(home: "/Users/someone", isExecutable: onlyLocal), "/Users/someone/.local/bin/gh")
    }
}
