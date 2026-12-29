import Foundation

/// JSON at the application-control boundary. No raw preferences or credentials.
public enum AppControlValue: Codable, Equatable, Sendable {
    case string(String), bool(Bool), int(Int), object([String: AppControlValue]), array([AppControlValue]), null
    /// A fractional number (live levels of `drop_live`). Whole numbers decode as `int`.
    case double(Double)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: Self].self) { self = .object(v) }
        else { self = .array(try c.decode([Self].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    public var string: String? { if case .string(let v) = self { return v }; return nil }
    public var object: [String: Self]? { if case .object(let v) = self { return v }; return nil }
    public var int: Int? { if case .int(let v) = self { return v }; return nil }
    public var double: Double? { if case .double(let v) = self { return v }; return nil }
    public var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    public var array: [Self]? { if case .array(let v) = self { return v }; return nil }
}

public struct AppControlRequest: Codable, Equatable {
    public let operation: String
    public let arguments: [String: AppControlValue]
    public init(_ operation: String, arguments: [String: AppControlValue] = [:]) {
        self.operation = operation
        self.arguments = arguments
    }
}

public struct AppControlResponse: Codable, Equatable {
    public let ok: Bool
    public let data: AppControlValue

    public static func success(_ data: AppControlValue) -> Self { Self(ok: true, data: data) }
    public static func failure(_ code: String, _ message: String, details: AppControlValue? = nil) -> Self {
        var data: [String: AppControlValue] = ["code": .string(code), "message": .string(message)]
        data["details"] = details
        return Self(ok: false, data: .object(data))
    }
}

extension AppControlRequest {
    /// Validate the shape at both ends of the broker connection. Never echo
    /// invalid values back to the client. The app checks credential policy,
    /// transport details and limits before presenting anything for review.
    public var connectorArgumentError: AppControlResponse? {
        switch operation {
        case "connectors_list":
            return arguments.isEmpty ? nil : .failure("invalid_arguments", "Listing connectors takes no arguments.")
        case "connector_propose":
            let invalid = AppControlResponse.failure("invalid_arguments",
                "Provide a name and one of command (optional args and secretEnv), url (optional secretHeaders), or folder. Use string arrays and only secret names. Never send credentials.")
            func nonempty(_ value: AppControlValue?) -> Bool {
                guard let text = value?.string else { return false }
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard nonempty(arguments["name"]),
                  let payload = try? JSONEncoder().encode(arguments), payload.count <= 16_384 else { return invalid }
            let optional: Set<String>
            let transport: String
            if arguments["command"] != nil {
                transport = "command"
                optional = ["args", "secretEnv"]
            } else if arguments["url"] != nil {
                transport = "url"
                optional = ["secretHeaders"]
            } else {
                transport = "folder"
                optional = []
            }
            guard nonempty(arguments[transport]),
                  Set(arguments.keys).isSubset(of: optional.union(["name", transport])) else { return invalid }
            for key in optional where arguments[key] != nil {
                guard let values = arguments[key]?.array, values.allSatisfy({ nonempty($0) }) else { return invalid }
            }
            return nil
        default: return nil
        }
    }
}
