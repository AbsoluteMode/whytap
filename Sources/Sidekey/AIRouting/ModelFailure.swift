import Foundation

/// Common, content-free diagnosis. The UI owns the input and the action,
/// never the transport. Only an interrupted text completion carries a preview
/// and it must not reach logging, telemetry or a persisted failure reason.
struct ModelFailure: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    enum Kind: String, Sendable {
        case offline, unavailable, configuration, key, access, billing, rate, model
        case loading, local, incomplete, empty, rejected, unknown, unconfirmed, insertion, destination
    }
    let kind: Kind
    let status: Int?
    let retryAt: Date?
    let preview: String?

    init(_ kind: Kind, status: Int? = nil, retryAt: Date? = nil, preview: String? = nil) {
        self.kind = kind
        self.status = status
        self.retryAt = kind == .rate ? retryAt : nil
        self.preview = kind == .incomplete ? preview : nil
    }

    static func http(_ status: Int, object: [String: Any]? = nil, retryAfter: String? = nil,
                     now: Date = Date()) -> Self {
        let error = object?["error"] as? [String: Any]
        let detail = object?["detail"] as? [String: Any]
        let details = error?["details"] as? [[String: Any]] ?? []
        let codes = [error?["code"], error?["type"], error?["status"], detail?["status"]]
            .compactMap { $0 as? String } + details.compactMap { $0["reason"] as? String }
        let code = status == 200 ? (error?["code"] as? Int ?? status) : status
        let kind: Kind
        if codes.contains(where: ["insufficient_quota", "quota_exceeded", "billing_hard_limit_reached",
                                  "credit_balance_exhausted", "billing_not_active", "credit_balance_too_low", "insufficient_credits"].contains) {
            kind = .billing
        } else if codes.contains(where: ["invalid_api_key", "invalid_key", "API_KEY_INVALID"].contains) {
            kind = .key
        } else if codes.contains("missing_permissions") {
            kind = .access
        } else if codes.contains("model_not_found") {
            kind = .model
        } else {
            switch code {
            case 401: kind = .key
            case 402: kind = .billing
            case 403: kind = .access
            case 404, 410: kind = .model
            case 429: kind = .rate
            case 408, 500...599: kind = .unavailable
            case 400, 413, 422: kind = .rejected
            default: kind = .unknown
            }
        }
        return Self(kind, status: code, retryAt: retryAfter.flatMap { delay($0, now: now) })
    }

    private static func delay(_ raw: String, now: Date) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seconds = Int(value), (1...86400).contains(seconds) {
            return now.addingTimeInterval(TimeInterval(seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value), date > now,
              date.timeIntervalSince(now) <= 86400 else { return nil }
        return date
    }

    static func http(_ response: HTTPURLResponse, body: Data) -> Self {
        http(response.statusCode, object: (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
             retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
    }

    init(error: Error) {
        if let fault = error as? Self { self = fault; return }
        if let stream = error as? StreamingSessionError {
            switch stream {
            case .unauthorized: self.init(.key)
            case .rateLimited: self.init(.rate)
            case .localModelPreparing: self.init(.loading)
            case .localModelFailed: self.init(.local)
            case .localModelNoText: self.init(.empty)
            case .unsupported: self.init(.model)
            case .transportFailed, .watchdogTimeout, .endOfStreamSendFailed: self.init(.unavailable)
            default: self.init(.unknown)
            }
            return
        }
        if let llm = error as? OpenRouterLLMError {
            switch llm {
            case .unexpectedStatus(let code, _): self = Self.http(code)
            case .missingKey: self.init(.key)
            case .missingModel, .missingBaseURL, .invalidBaseURL, .notConfigured: self.init(.configuration)
            case .outputLimitReached: self.init(.incomplete)
            case .emptyContent: self.init(.empty)
            case .inputRejected: self.init(.rejected)
            case .decoding: self.init(.unknown)
            }
            return
        }
        if let batch = error as? ProviderBatchTranscriptionError, case .httpStatus(let code) = batch {
            self = Self.http(code)
            return
        }
        if error is BatchTranscriptionUnavailable { self.init(.configuration); return }
        if error is AppDelegate.BatchRecoveryTimeout { self.init(.unavailable); return }
        if error is FeatureRouteError { self.init(.configuration); return }
        switch ProviderFailure(error) {
        case .noConnection: self.init(.offline)
        case .notResponding: self.init(.unavailable)
        case .keyRefused: self.init(.key)
        case .missingPermission, .refused: self.init(.access)
        case .outOfCredit: self.init(.billing)
        case .busy: self.init(.rate)
        case .localModelPreparing: self.init(.loading)
        case .localModelFailed: self.init(.local)
        case .localModelNoText: self.init(.empty)
        case nil: self.init(.unknown)
        }
    }

    var description: String {
        switch kind {
        case .key: "The provider rejected the API key"
        case .configuration: "Check the model settings"
        case .access: "The provider denied access"
        case .billing: "Check your balance or spending limit"
        case .model: "Model or endpoint unavailable"
        case .offline: "No connection"
        case .unavailable: "The provider isn’t responding"
        case .rate: "Too many requests"
        case .local: "The local model couldn’t load"
        case .loading: "The local model is still loading"
        case .empty: "No text returned"
        case .incomplete: "The answer was cut short"
        case .rejected: "The provider declined this request"
        case .insertion: "Your text is ready"
        case .destination: "Smart settings changed"
        case .unknown: "Couldn’t finish the request"
        case .unconfirmed: "The action couldn’t be confirmed"
        }
    }
    var errorDescription: String? { description }
    var setupAction: String? {
        switch kind {
        case .key: "Fix key"
        case .billing: "Check billing"
        case .access, .model: "Change model"
        case .local, .loading, .configuration: "Model settings"
        default: nil
        }
    }

    @MainActor func record(for account: ProviderAccount?) {
        guard let account, account != .thisMac else { return }
        switch kind {
        case .key: KeyStatusStore.shared.set(.rejected(.invalidKey), for: account, at: Date())
        case .billing: KeyStatusStore.shared.set(.rejected(.outOfCredit), for: account, at: Date())
        default: break
        }
    }
}
