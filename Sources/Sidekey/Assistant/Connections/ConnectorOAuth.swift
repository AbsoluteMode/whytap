import Foundation

/// Endpoints come from the built-in service catalog, never an imported server
/// or an OAuth response. Only the client credentials can be supplied by a user.
struct ConnectorOAuthConfig: Sendable, CustomStringConvertible {
    enum Kind: Sendable { case standard, google, slack }

    let authorizationURL: URL
    let tokenURL: URL
    let registrationURL: URL?
    let clientID: String?
    let clientSecret: String?
    let scopes: [String]
    let kind: Kind
    let resource: URL?
    /// A configured issuer advertises RFC 9207 and must identify itself on return.
    let issuer: URL?

    var description: String { "ConnectorOAuthConfig(\(kind))" }

    init(authorizationURL: URL, tokenURL: URL, registrationURL: URL? = nil,
         clientID: String? = nil, clientSecret: String? = nil, scopes: [String],
         kind: Kind, resource: URL? = nil, issuer: URL? = nil) {
        self.authorizationURL = authorizationURL
        self.tokenURL = tokenURL
        self.registrationURL = registrationURL
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.scopes = scopes
        self.kind = kind
        self.resource = resource
        self.issuer = issuer
    }

    func validate() throws {
        let endpoints = [authorizationURL, tokenURL, registrationURL, resource, issuer].compactMap { $0 }
        guard endpoints.allSatisfy({ url in
            url.scheme == "https" && url.host?.isEmpty == false && url.user == nil &&
                url.password == nil && url.fragment == nil
        }), authorizationURL.query == nil,
            scopes.allSatisfy({ !$0.isEmpty && !$0.contains(where: { $0.isWhitespace || $0 == "," }) })
        else { throw ConnectorOAuthError.configuration }
    }
}

struct ConnectorOAuthToken: Codable, Sendable, Equatable, CustomStringConvertible {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    let clientID: String
    let clientSecret: String?

    var description: String { "ConnectorOAuthToken(redacted)" }
}

/// Only fixed text crosses the sign-in boundary. Provider replies, request
/// parameters and URLSession error details can all contain credentials.
enum ConnectorOAuthError: LocalizedError, Equatable {
    case configuration, registration, browser, denied, googleAccountMismatch, expired, issuer, scopes, exchange, reconnect, network

    var errorDescription: String? {
        switch self {
        case .configuration: return "Check the OAuth app settings and try again."
        case .registration: return "The service couldn’t register Whytap for sign-in."
        case .browser: return "Couldn’t start browser sign-in. Close any other sign-in attempts and try again."
        case .denied: return "The service didn’t grant access."
        case .googleAccountMismatch: return "Sign in with the Google Account that created this Personal mode app."
        case .expired: return "Sign-in timed out. Try connecting again."
        case .issuer: return "Whytap couldn’t verify which service answered. Try connecting again."
        case .scopes: return "The service didn’t grant all the requested permissions. Reconnect to review them."
        case .exchange: return "Couldn’t complete sign-in. Check the OAuth app settings and try again."
        case .reconnect: return "Access has expired. Reconnect this service."
        case .network: return "Couldn’t reach the sign-in service. Check your connection and try again."
        }
    }
}

enum ConnectorOAuth {
    static let slackRedirectPort: UInt16 = 51869
    static let slackRedirectURI = "http://localhost:\(slackRedirectPort)/callback"
    typealias Send = @Sendable (URLRequest) async throws -> MCPValue

    @MainActor
    static func signIn(_ config: ConnectorOAuthConfig, browser: ConnectorBrowser = .system) async throws -> ConnectorOAuthToken {
        try await signIn(config, send: { try await ConnectorOAuthHTTP.send($0) },
                         openBrowser: { await browser.open($0) })
    }

    @MainActor
    static func signIn(_ config: ConnectorOAuthConfig, send: @escaping Send,
                       openBrowser: @escaping @MainActor (URL) async -> Bool,
                       timeout: TimeInterval = 180) async throws -> ConnectorOAuthToken {
        try Task.checkCancellation()
        try config.validate()
        if let id = config.clientID {
            guard !id.isEmpty, id.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw ConnectorOAuthError.configuration
            }
        } else if config.registrationURL == nil {
            throw ConnectorOAuthError.configuration
        }
        guard let state = try? CalendarPKCE.random(), let verifier = try? CalendarPKCE.random() else {
            throw ConnectorOAuthError.configuration
        }
        let browser = ConnectorOAuthBrowser(openBrowser: openBrowser, timeout: timeout)
        let grant = try await browser.authorize(config, state: state) { redirect in
            let clientID = try await clientID(for: config, redirect: redirect, send: send)
            let url = try authorizationURL(config, clientID: clientID, redirect: redirect, state: state, verifier: verifier)
            return (url, clientID)
        }
        try Task.checkCancellation()
        return try await exchange(config, clientID: grant.clientID, secret: config.clientSecret,
                                  fields: ["grant_type": "authorization_code", "code": grant.code,
                                           "redirect_uri": grant.redirect, "code_verifier": verifier],
                                  previousRefresh: nil, send: send)
    }

    static func refresh(_ token: ConnectorOAuthToken, config: ConnectorOAuthConfig) async throws -> ConnectorOAuthToken {
        try await refresh(token, config: config, send: { try await ConnectorOAuthHTTP.send($0) })
    }

    static func refresh(_ token: ConnectorOAuthToken, config: ConnectorOAuthConfig, send: Send) async throws -> ConnectorOAuthToken {
        try Task.checkCancellation()
        try config.validate()
        guard let refresh = token.refreshToken, !refresh.isEmpty, !token.clientID.isEmpty,
              config.clientID == nil || config.clientID == token.clientID else { throw ConnectorOAuthError.reconnect }
        return try await exchange(config, clientID: token.clientID, secret: token.clientSecret,
                                  fields: ["grant_type": "refresh_token", "refresh_token": refresh],
                                  previousRefresh: refresh, send: send)
    }

    private static func clientID(for config: ConnectorOAuthConfig, redirect: String, send: Send) async throws -> String {
        if let id = config.clientID, !id.isEmpty { return id }
        guard let url = config.registrationURL, config.kind == .standard, config.clientSecret == nil else {
            throw ConnectorOAuthError.configuration
        }
        // Register the exact listener we already own as a public native client.
        var body: [String: Any] = [
            "client_name": "Whytap", "redirect_uris": [redirect],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"], "token_endpoint_auth_method": "none"
        ]
        if !config.scopes.isEmpty { body["scope"] = config.scopes.joined(separator: " ") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let reply = try await send(request)
        guard let id = reply["client_id"]?.string, !id.isEmpty,
              reply["error"] == nil,
              reply["token_endpoint_auth_method"] == nil || reply["token_endpoint_auth_method"]?.string == "none",
              reply["redirect_uris"] == nil || reply["redirect_uris"]?.array == [.string(redirect)]
        else { throw ConnectorOAuthError.registration }
        return id
    }

    static func authorizationURL(_ config: ConnectorOAuthConfig, clientID: String,
                                 redirect: String, state: String, verifier: String) throws -> URL {
        var fields = ["client_id": clientID, "redirect_uri": redirect, "state": state, "response_type": "code",
                      "code_challenge": CalendarPKCE.challenge(verifier), "code_challenge_method": "S256"]
        if config.kind == .slack {
            // Slack desktop PKCE grants user scopes only.
            fields["user_scope"] = config.scopes.joined(separator: ",")
        } else if !config.scopes.isEmpty {
            fields["scope"] = config.scopes.joined(separator: " ")
        }
        if config.kind == .google {
            fields["access_type"] = "offline"
            // Personal mode accepts only the creator of the OAuth app, who
            // may not be the active account in the selected browser.
            fields["prompt"] = "select_account consent"
        }
        fields["resource"] = config.resource?.absoluteString
        var components = URLComponents(url: config.authorizationURL, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = String(decoding: CalendarHTTP.form(fields), as: UTF8.self)
        guard let url = components?.url else { throw ConnectorOAuthError.configuration }
        return url
    }

    private static func exchange(_ config: ConnectorOAuthConfig, clientID: String, secret: String?,
                                 fields: [String: String], previousRefresh: String?, send: Send) async throws -> ConnectorOAuthToken {
        var values = fields
        values["client_id"] = clientID
        values["resource"] = config.resource?.absoluteString
        let secret = config.kind == .slack ? nil : secret
        if let secret, !secret.isEmpty { values["client_secret"] = secret }
        var request = URLRequest(url: config.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = CalendarHTTP.form(values)
        try Task.checkCancellation()
        let reply = try await send(request)
        try Task.checkCancellation()
        return try parseToken(reply, config: config, clientID: clientID, secret: secret, previousRefresh: previousRefresh)
    }

    static func parseToken(_ reply: MCPValue, config: ConnectorOAuthConfig, clientID: String, secret: String?,
                           previousRefresh: String?) throws -> ConnectorOAuthToken {
        let failure: ConnectorOAuthError = previousRefresh == nil ? .exchange : .reconnect
        guard reply["error"] == nil else { throw failure }
        let token: MCPValue
        if config.kind == .slack {
            // Installation responses contain a nested user grant. A refresh
            // may return that same user grant at the top level. Never use a bot.
            guard reply["ok"]?.bool == true else { throw failure }
            token = reply["authed_user"] ?? reply
            guard token["token_type"]?.string == "user" else { throw failure }
        } else {
            token = reply
            guard token["token_type"]?.string?.lowercased() == "bearer" else { throw failure }
        }
        guard let access = token["access_token"]?.string, !access.isEmpty,
              access.utf8.allSatisfy({ (33...126).contains($0) }) else { throw failure }
        var refresh = previousRefresh
        if let rotated = token["refresh_token"] {
            guard let value = rotated.string, !value.isEmpty else { throw failure }
            refresh = value
        }
        if let scope = token["scope"] {
            var granted = scope.string?.split { $0 == "," || $0.isWhitespace }.map(String.init)
                ?? scope.array?.compactMap(\.string) ?? []
            // offline_access requests a refresh token, not an API permission.
            if refresh != nil { granted.append("offline_access") }
            guard Set(config.scopes).isSubset(of: granted) else { throw ConnectorOAuthError.scopes }
        }
        var expiresAt: Date?
        if let expiry = token["expires_in"] {
            guard let seconds = expiry.int, seconds > 0 else { throw failure }
            expiresAt = Date().addingTimeInterval(TimeInterval(seconds))
        }
        return ConnectorOAuthToken(accessToken: access, refreshToken: refresh, expiresAt: expiresAt,
                                   clientID: clientID, clientSecret: secret)
    }
}

private final class ConnectorOAuthHTTP: NSObject, URLSessionTaskDelegate {
    static func send(_ request: URLRequest) async throws -> MCPValue {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: ConnectorOAuthHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw ConnectorOAuthError.network }
            guard (200..<300).contains(http.statusCode) else {
                switch http.statusCode {
                case 400, 401, 403: return .object(["error": .bool(true)])
                default: throw ConnectorOAuthError.network
                }
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 262_144 else { throw ConnectorOAuthError.exchange }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard let reply = try? MCPValue.decode(data), reply.object != nil else { throw ConnectorOAuthError.exchange }
            return reply
        } catch let error as ConnectorOAuthError { throw error }
        catch { try Task.checkCancellation(); throw ConnectorOAuthError.network }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
