import Foundation

/// Wire protocol between the `whytap` CLI / MCP server and the app's Case
/// broker: newline-delimited JSON over a Unix socket, one request per
/// connection. Secret values only ever appear in authorized run responses.
public enum CaseBrokerRequest: Codable, Equatable {
    /// Non-secret, allowlisted application controls. Separate from Case authority.
    case appControl(AppControlRequest)
    case job(CaseJobAction)
    case listProjects
    case listKeys(project: String?)
    case openKeyForm(CaseKeyDraft)
    case createProject(name: String)
    case deleteProjects([CaseProjectRemoval])
    case resolveRun(project: String?, only: [String]?, command: String, cwd: String)
}

/// One explicit selection from case_list_projects. The helper and the app
/// validate independently. A selection can never represent "everything else".
public struct CaseProjectRemoval: Codable, Equatable {
    public static let maxProjects = 128
    public let name: String
    public let keyCount: Int

    public init(name: String, keyCount: Int) {
        self.name = name
        self.keyCount = keyCount
    }

    public static func isValid(_ projects: [Self]) -> Bool {
        guard (1...maxProjects).contains(projects.count) else { return false }
        var names = Set<String>()
        return projects.allSatisfy {
            $0.keyCount >= 0 && $0.name.utf8.count <= 256 && CaseProjectInfo.mcpName($0.name) == $0.name
                && !$0.name.contains("*") && !$0.name.contains("?")
                && $0.name.caseInsensitiveCompare("General") != .orderedSame
                && names.insert($0.name.lowercased()).inserted
        }
    }
}

/// Public metadata only. The helper validates before sending and the broker
/// checks the decoded request again before presenting anything.
public struct CaseKeyDraft: Codable, Equatable {
    public let project: String
    public let name: String?
    public let description: String?

    public init(project: String, name: String? = nil, description: String? = nil) {
        self.project = project
        self.name = name
        self.description = description
    }

    static let namePattern = #"^[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)*$"#

    public var isValid: Bool {
        func singleLine(_ text: String, limit: Int) -> Bool {
            !text.isEmpty && text.count <= limit && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
                && text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        }
        guard CaseProjectInfo.mcpName(project) == project else { return false }
        if let name {
            // Only a canonical variable name. Never normalize an assignment
            // such as KEY=value into a publicly readable key name.
            guard singleLine(name, limit: 64), name.range(of: Self.namePattern, options: .regularExpression) != nil
            else { return false }
        }
        if let description {
            guard singleLine(description, limit: 200), !description.contains("=") else { return false }
        }
        return true
    }
}

public struct CaseProjectInfo: Codable, Equatable {
    public static let maxNameCharacters = 48

    /// Project creation and rename share the Case editor's name rules.
    public static func normalizedName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.count <= maxNameCharacters ? name : nil
    }

    /// The key form must be able to address a new project by its exact name.
    public static func mcpName(_ raw: String) -> String? {
        guard let name = normalizedName(raw), name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        else { return nil }
        return name
    }

    public let name: String
    public let description: String
    public let keyCount: Int

    public init(name: String, description: String, keyCount: Int) {
        self.name = name
        self.description = description
        self.keyCount = keyCount
    }
}

public struct CaseKeyInfo: Codable, Equatable {
    public let name: String
    public let description: String
    public let project: String

    public init(name: String, description: String, project: String) {
        self.name = name
        self.description = description
        self.project = project
    }
}

public enum CaseDenyReason: String, Codable, Equatable {
    case notRegistered, unknownAIApp, userDeclined, timedOut, touchIDFailed
    case unknownProject, unknownKey, untrustedHelper, vaultUnavailable
    case invalidKeyDraft, keyFormUnavailable
    case projectAlreadyExists, projectCreationDenied, invalidProjectName, projectSaveFailed
    case projectSelectionChanged
    case invalidJob, jobAlreadyExists, jobChanged, jobNotAuthorized, jobSaveFailed
}

public enum CaseBrokerResponse: Codable, Equatable {
    case appControl(AppControlResponse)
    case projects([CaseProjectInfo])
    case keys([CaseKeyInfo])
    /// Whytap took the draft. The user may still need to unlock or cancel.
    case keyFormAccepted
    case projectCreated
    case projectsDeleted
    case jobSaved, jobRevoked
    case jobs([CaseJobSpec])
    case jobRun(script: Data, environment: [String: String])
    /// Only for `resolveRun`.
    case runEnvironment([String: String])
    case ambiguous(key: String, projects: [CaseProjectInfo])
    case denied(reason: CaseDenyReason)
}

/// One message = one line of JSON terminated by `\n`.
public enum CaseBrokerCodec {
    public static func encodeLine<T: Encodable>(_ message: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(message)
        data.append(0x0A)
        return data
    }

    public static func decodeLine<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        var body = line
        while let last = body.last, last == 0x0A || last == 0x0D { body.removeLast() }
        return try JSONDecoder().decode(type, from: body)
    }
}

public enum CaseBrokerPaths {
    /// `sockaddr_un.sun_path` holds 104 bytes on macOS including the NUL.
    public static let maxSocketPathBytes = 103

    /// `~/Library/Application Support/<bundleID>/case-broker.sock`, or the
    /// shorter `cb.sock` when the home directory is long enough that the
    /// full name would not fit in `sun_path`.
    public static func socketURL(bundleID: String) -> URL {
        socketURL(bundleID: bundleID, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    public static func socketURL(bundleID: String, home: URL) -> URL {
        let dir = home
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(bundleID, isDirectory: true)
        let preferred = dir.appendingPathComponent("case-broker.sock")
        if preferred.path.utf8.count <= maxSocketPathBytes { return preferred }
        return dir.appendingPathComponent("cb.sock")
    }
}
