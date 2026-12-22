import Darwin
import XCTest
@testable import WhytapCaseKit

final class CaseJobCommandTests: XCTestCase {
    private final class Broker: CaseBrokerCalling {
        var requests: [CaseBrokerRequest] = []
        let response: CaseBrokerResponse

        init(_ response: CaseBrokerResponse) { self.response = response }
        func send(_ request: CaseBrokerRequest) throws -> CaseBrokerResponse {
            requests.append(request)
            return response
        }
    }

    private let spec = CaseJobSpec(label: "example.daily", project: "Acme / dev",
                                   keys: ["TOKEN", "API_KEY"], script: "/Users/example/Example Jobs/daily.sh")
    private let secret = "sample-token-W5JD9k"
    private var allow: [String] {
        ["allow", spec.label, "-p", spec.project, "--only", "TOKEN, API_KEY", "--script", spec.script]
    }

    private func invoke(_ args: [String], _ broker: Broker) throws -> (code: Int32, out: String, err: String) {
        let cwd = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: cwd) }
        let out = cwd.appendingPathComponent("stdout")
        let err = cwd.appendingPathComponent("stderr")
        try Data().write(to: out)
        try Data().write(to: err)
        let stdout = try FileHandle(forWritingTo: out)
        let stderr = try FileHandle(forWritingTo: err)
        let code = CaseCommand(client: broker, cwd: cwd, stdout: stdout, stderr: stderr)
            .run(args: ["case", "job"] + args)
        try stdout.close()
        try stderr.close()
        return (code, try String(contentsOf: out, encoding: .utf8), try String(contentsOf: err, encoding: .utf8))
    }

    func testAllowListAndRevokeUseOnlyPublicMetadata() throws {
        let save = Broker(.jobSaved)
        XCTAssertEqual(try invoke(allow, save).code, 0)
        XCTAssertEqual(save.requests, [.job(.allow(spec))])

        let list = Broker(.jobs([spec]))
        let result = try invoke(["list"], list)
        XCTAssertEqual(list.requests, [.job(.list)])
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.out.contains("example.daily\tAcme / dev\tTOKEN,API_KEY\t/Users/example/Example Jobs/daily.sh"))

        let revoke = Broker(.jobRevoked)
        XCTAssertEqual(try invoke(["revoke", spec.label], revoke).code, 0)
        XCTAssertEqual(revoke.requests, [.job(.revoke(label: spec.label))])
    }

    func testInvalidArgumentsNeverReachTheBroker() throws {
        let broker = Broker(.jobSaved)
        var malformed = [
            [], ["list", spec.label], ["run"], ["revoke", "bad name"], ["run", "--help"],
            ["run", spec.label, "--", "/bin/true"], ["run", spec.label, "-p", "other"],
            ["revoke", spec.label, "--only", "TOKEN"], Array(allow.dropLast()),
            allow + ["--script", "/tmp/substitution.sh"]
        ]
        for (index, value) in [(2, "--only"), (4, "-p"), (5, ""), (5, "TOKEN,"),
                               (5, "TOKEN,TOKEN"), (5, "TOKEN,,API_KEY"), (5, "PATH"),
                               (5, "TOKEN=bad"), (7, "relative.sh")] {
            var args = allow
            args[index] = value
            malformed.append(args)
        }
        for args in malformed {
            XCTAssertEqual(try invoke(args, broker).code, CaseCommand.exitUsage, "\(args)")
        }
        XCTAssertTrue(broker.requests.isEmpty)
    }

    func testRunOnlySendsLabelAndUsesApprovedScriptInCleanHome() throws {
        let script = #"""
        #!/bin/sh
        test "$#" -eq 0 || exit 41
        test "$PWD" = "$HOME" || exit 42
        test "$PATH" = "/usr/bin:/bin:/usr/sbin:/sbin" || exit 43
        test -z "$TMPDIR$LOGNAME$USER$TERM_PROGRAM$XCTestConfigurationFilePath" || exit 44
        printf '%s\n' "$HOME"
        printf '%s' "$TOKEN"
        printf '%s' "$TOKEN" >&2
        exit 17
        """#
        let broker = Broker(.jobRun(script: Data(script.utf8), environment: ["TOKEN": secret]))
        let result = try invoke(["run", spec.label], broker)
        XCTAssertEqual(broker.requests, [.job(.run(label: spec.label))])
        XCTAssertEqual(result.code, 17)
        let home = try XCTUnwrap(getpwuid(getuid())?.pointee.pw_dir)
        XCTAssertEqual(result.out, String(cString: home) + "\n[case:hidden]")
        XCTAssertEqual(result.err, "[case:hidden]")
    }

    func testDenialsAndMismatchedResponsesDoNotRunAnything() throws {
        for reason: CaseDenyReason in [.jobChanged, .jobNotAuthorized, .invalidJob, .jobSaveFailed] {
            let result = try invoke(["run", spec.label], Broker(.denied(reason: reason)))
            XCTAssertEqual(result.code, CaseCommand.exitDenied)
            XCTAssertTrue(result.out.isEmpty)
            XCTAssertFalse(result.err.contains("Connect"))
        }
        let unexpected = Broker(.jobRun(script: Data("#!/bin/sh\necho unexpected\n".utf8),
                                        environment: ["TOKEN": secret]))
        for args in [allow, ["list"], ["revoke", spec.label]] {
            let result = try invoke(args, unexpected)
            XCTAssertEqual(result.code, CaseCommand.exitUnavailable)
            XCTAssertTrue(result.out.isEmpty)
            XCTAssertFalse(result.err.contains(secret))
        }
    }

    func testShellOwnedKeysCannotBeApprovedOrInjected() throws {
        for key in ["PPID", "RANDOM", "LINENO", "SHLVL", "BASH", "BASHPID", "OPTIND", "SECONDS",
                    "UID", "EUID", "GROUPS", "OPTARG", "OPTERR", "HOSTNAME", "PS1", "POSIXLY_CORRECT",
                    "PIPESTATUS", "DIRSTACK", "BASH_ENV", "TERM", "PROMPT_COMMAND", "SHELLOPTS"] {
            XCTAssertFalse(CaseJobSpec.validKey(key), key)
            var args = allow
            args[5] = "TOKEN,\(key)"
            let broker = Broker(.jobSaved)
            XCTAssertEqual(try invoke(args, broker).code, CaseCommand.exitUsage, key)
            XCTAssertTrue(broker.requests.isEmpty)
        }
        XCTAssertTrue(CaseJobSpec.validKey("SERVICE_HOSTNAME"))
        XCTAssertTrue(CaseJobSpec.validKey("TOKEN_EXPIRY_SECONDS"))
    }

    func testJobMasksNonEmptyShortValuesOnBothStreamsOnly() throws {
        let script = #"""
        #!/bin/sh
        printf '%s|%s|%s|%s' "$ONE" "$TWO" "$THREE" "$EMPTY"
        printf '%s|%s|%s|%s' "$ONE" "$TWO" "$THREE" "$EMPTY" >&2
        """#
        let environment = ["ONE": "x", "TWO": "π", "THREE": "猫", "EMPTY": ""]
        let reply = Broker(.jobRun(script: Data(script.utf8), environment: environment))
        let result = try invoke(["run", spec.label], reply)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.out, "[case:hidden]|[case:hidden]|[case:hidden]|")
        XCTAssertEqual(result.err, result.out)

        let original = CaseOutputMasker(secrets: Array(environment.values))
        let short = Data("x|π|猫|".utf8)
        XCTAssertEqual(original.feed(short) + original.finish(), short)
        let empty = CaseOutputMasker(secrets: [""], maskShortLiterals: true)
        XCTAssertEqual(empty.feed(short) + empty.finish(), short)
    }

    func testShortLiteralPrefixOfLongSecretStaysMaskedAcrossReads() {
        let mask = CaseOutputMasker(secrets: ["ab", "abcde", ""], maskShortLiterals: true)
        var output = mask.feed(Data("a".utf8))
        output += mask.feed(Data("bc".utf8))
        output += mask.feed(Data("de ab".utf8))
        output += mask.finish()
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "[case:hidden] [case:hidden]")
    }

    func testInvalidRunPayloadsFailClosed() throws {
        let good = Data("#!/bin/sh\necho unexpected\n".utf8)
        for (script, env) in [(Data("echo unexpected".utf8), ["TOKEN": secret]), (good, [:]),
                              (good, ["TOKEN": secret + "\0tail"]), (good, ["BASH_ENV": secret]),
                              (good, ["HOME": secret]), (good, ["DYLD_INSERT_LIBRARIES": secret])] {
            let result = try invoke(["run", spec.label], Broker(.jobRun(script: script, environment: env)))
            XCTAssertEqual(result.code, 126)
            XCTAssertTrue(result.out.isEmpty)
            XCTAssertFalse(result.err.contains(secret))
        }
    }

    func testEarlyExecAndFullOutputPipesDoNotBlockTheScriptWriter() throws {
        for command in ["exec /usr/bin/true",
                        "dd if=/dev/zero bs=1024 count=100 2>/dev/null\nprintf '%s' \"$TOKEN\" >&2"] {
            let header = "#!/bin/sh\n\(command)\n#"
            let script = header + String(repeating: "x", count: CaseJobSpec.maxScriptBytes - header.utf8.count)
            let broker = Broker(.jobRun(script: Data(script.utf8), environment: ["TOKEN": secret]))
            let result = try invoke(["run", spec.label], broker)
            XCTAssertEqual(result.code, 0)
            if command.hasPrefix("dd") {
                XCTAssertEqual(result.out.utf8.count, 100 * 1024)
                XCTAssertEqual(result.err, "[case:hidden]")
            }
        }
    }

    func testAStoppedOutputReaderDoesNotBlockCancellation() throws {
        let downstream = Pipe()
        // The script's output deliberately exceeds the unread CLI pipe's capacity.
        let script = Data("#!/bin/sh\nexec /bin/dd if=/dev/zero bs=1024 count=500\n".utf8)
        let deadline = DispatchTime.now() + .milliseconds(200)
        let code = try CaseJobRunner.run(script: script, environment: ["TOKEN": secret],
                                         stdout: downstream.fileHandleForWriting, stderr: .nullDevice,
                                         cancelled: { DispatchTime.now() >= deadline })
        XCTAssertEqual(code, 128 + SIGTERM)
    }

    func testSignalAndCancellationAreNotReportedAsSuccess() throws {
        let broker = Broker(.jobRun(script: Data("#!/bin/sh\nkill -TERM $$\n".utf8), environment: ["TOKEN": secret]))
        XCTAssertEqual(try invoke(["run", spec.label], broker).code, 128 + SIGTERM)
        var checks = 0
        let code = try CaseJobRunner.run(script: Data("#!/bin/sh\nexec /bin/sleep 3\n".utf8),
                                         environment: ["TOKEN": secret], stdout: .nullDevice,
                                         stderr: .nullDevice, cancelled: {
            checks += 1
            return checks > 2
        })
        XCTAssertEqual(code, 128 + SIGTERM)
    }
}
