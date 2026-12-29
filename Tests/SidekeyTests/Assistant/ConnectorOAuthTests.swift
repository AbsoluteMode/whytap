import XCTest
@testable import Sidekey

@MainActor
final class ConnectorOAuthTests: XCTestCase {
    private let tokenURL = URL(string: "https://provider.example/token")!
    private let authorizationURL = URL(string: "https://provider.example/authorize")!
    private let registrationURL = URL(string: "https://provider.example/register")!
    private let resource = URL(string: "https://provider.example/mcp")!
    private let issuer = URL(string: "https://provider.example")!

    private actor Provider {
        private(set) var requests: [URLRequest] = []
        let replies: [MCPValue]

        init(_ replies: [MCPValue]) { self.replies = replies }

        func send(_ request: URLRequest) throws -> MCPValue {
            requests.append(request)
            guard requests.count <= replies.count else { throw ConnectorOAuthError.network }
            return replies[requests.count - 1]
        }
    }

    private func fields(_ url: URL) throws -> [String: String] {
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Set(items.map(\.name)).count, items.count)
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    private func body(_ request: URLRequest) throws -> [String: String] {
        let data = try XCTUnwrap(request.httpBody)
        let url = try XCTUnwrap(URL(string: "https://test.example/?" + String(decoding: data, as: UTF8.self)))
        return try fields(url)
    }

    /// The only socket in this test is the app's own loopback callback. The
    /// browser and both provider requests are replaced with fixtures.
    private func approve(_ config: ConnectorOAuthConfig, provider: Provider) async throws -> (ConnectorOAuthToken, URL) {
        let opened = expectation(description: "authorization URL ready")
        var authorization: URL?
        let task = Task {
            try await ConnectorOAuth.signIn(config, send: { try await provider.send($0) }, openBrowser: {
                authorization = $0
                opened.fulfill()
                return true
            }, timeout: 5)
        }
        defer { task.cancel() }
        await fulfillment(of: [opened], timeout: 3)
        let url = try XCTUnwrap(authorization)
        let params = try fields(url)
        let redirect = try XCTUnwrap(params["redirect_uri"])
        XCTAssertTrue(redirect.hasPrefix("http://127.0.0.1:"))
        let state = try XCTUnwrap(params["state"])
        XCTAssertEqual(state.count, 43)
        var callback = try XCTUnwrap(URLComponents(string: redirect))
        callback.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "code", value: "fixture-code")]
        if let issuer = config.issuer { callback.queryItems?.append(URLQueryItem(name: "iss", value: issuer.absoluteString)) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: XCTUnwrap(callback.url))
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Referrer-Policy"), "no-referrer")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("fixture-code"))
        return (try await task.value, url)
    }

    func testDynamicRegistrationUsesExactLoopbackAndBindsTheCodeToItsResourceAndVerifier() async throws {
        let config = ConnectorOAuthConfig(authorizationURL: authorizationURL, tokenURL: tokenURL,
                                          registrationURL: registrationURL, scopes: ["read", "write"],
                                          kind: .standard, resource: resource, issuer: issuer)
        let provider = Provider([
            .object(["client_id": .string("registered"), "token_endpoint_auth_method": .string("none")]),
            .object(["access_token": .string("access"), "token_type": .string("Bearer"),
                     "expires_in": .number(3600), "refresh_token": .string("refresh"), "scope": .string("write read")])
        ])
        let (token, url) = try await approve(config, provider: provider)
        let params = try fields(url)
        let requests = await provider.requests
        XCTAssertEqual(requests.map(\.url), [registrationURL, tokenURL])
        let registration = try MCPValue.decode(XCTUnwrap(requests.first?.httpBody))
        let redirect = try XCTUnwrap(params["redirect_uri"])
        XCTAssertEqual(registration["redirect_uris"], .array([.string(redirect)]))
        XCTAssertEqual(registration["token_endpoint_auth_method"], .string("none"))
        XCTAssertEqual(registration["grant_types"], .array([.string("authorization_code"), .string("refresh_token")]))
        XCTAssertNil(params["prompt"])
        XCTAssertEqual(params["scope"], "read write")
        XCTAssertEqual(params["client_id"], "registered")
        XCTAssertEqual(params["resource"], resource.absoluteString)
        XCTAssertEqual(params["code_challenge_method"], "S256")
        XCTAssertNil(params["code_verifier"])
        let exchange = try body(XCTUnwrap(requests.last))
        XCTAssertEqual(exchange["grant_type"], "authorization_code")
        XCTAssertEqual(exchange["code"], "fixture-code")
        XCTAssertEqual(exchange["redirect_uri"], redirect)
        XCTAssertEqual(exchange["resource"], resource.absoluteString)
        XCTAssertNil(exchange["client_secret"])
        let verifier = try XCTUnwrap(exchange["code_verifier"])
        XCTAssertEqual(verifier.count, 43)
        XCTAssertNotEqual(verifier, params["state"])
        XCTAssertEqual(params["code_challenge"], CalendarPKCE.challenge(verifier))
        XCTAssertEqual(token.clientID, "registered")
        XCTAssertEqual(token.accessToken, "access")
        XCTAssertEqual(token.refreshToken, "refresh")
        XCTAssertGreaterThan(try XCTUnwrap(token.expiresAt).timeIntervalSinceNow, 3500)
    }

    func testGoogleRequestsAccountSelectionAndOfflineConsentWithoutExposingClientSecret() async throws {
        let secret = "secret+&=/value"
        let config = ConnectorOAuthConfig(authorizationURL: authorizationURL, tokenURL: tokenURL,
                                          clientID: "installed", clientSecret: secret, scopes: ["read"], kind: .google)
        let provider = Provider([.object(["access_token": .string("test-access"), "token_type": .string("bearer"),
                                         "refresh_token": .string("test-refresh"), "expires_in": .number(3600)])])
        let (token, url) = try await approve(config, provider: provider)
        let params = try fields(url)
        XCTAssertEqual(params["access_type"], "offline")
        XCTAssertEqual(params["prompt"], "select_account consent")
        XCTAssertNil(params["login_hint"])
        XCTAssertNil(params["client_secret"])
        XCTAssertFalse(url.absoluteString.contains("secret"))
        let requests = await provider.requests
        XCTAssertEqual(requests.map(\.url), [tokenURL])
        XCTAssertEqual(try body(XCTUnwrap(requests.first))["client_secret"], secret)
        XCTAssertEqual(token.clientSecret, secret)
        XCTAssertFalse(String(describing: config).contains(secret))
        XCTAssertFalse(String(describing: token).contains("secret"))
        XCTAssertFalse(String(describing: token).contains("test-refresh"))
        XCTAssertEqual(try JSONDecoder().decode(ConnectorOAuthToken.self, from: JSONEncoder().encode(token)), token)
        let refreshed = try await ConnectorOAuth.refresh(token, config: config) { request in
            XCTAssertEqual(request.httpBody, CalendarHTTP.form([
                "grant_type": "refresh_token", "refresh_token": "test-refresh",
                "client_id": "installed", "client_secret": secret
            ]))
            return .object(["access_token": .string("new-access"), "token_type": .string("Bearer")])
        }
        XCTAssertEqual(refreshed.refreshToken, token.refreshToken)
        XCTAssertEqual(refreshed.clientSecret, token.clientSecret)
    }

    func testInsecureEndpointsAndWrongRegistrationAreRejectedBeforeOpeningABrowser() async {
        let insecure = URL(string: "http://provider.example/token")!
        let provider = Provider([.object(["client_id": .string("wrong"), "redirect_uris": .array([.string("https://elsewhere.example")])])])
        for endpoint in [insecure, tokenURL] {
            let config = ConnectorOAuthConfig(authorizationURL: authorizationURL, tokenURL: endpoint,
                                              registrationURL: registrationURL, scopes: ["read"], kind: .standard)
            do {
                _ = try await ConnectorOAuth.signIn(config, send: { try await provider.send($0) }, openBrowser: { _ in
                    XCTFail("Sign-in must stop before the browser opens")
                    return false
                }, timeout: 3)
                XCTFail("Unexpected grant")
            } catch {
                XCTAssertEqual(error as? ConnectorOAuthError, endpoint == insecure ? .configuration : .registration)
            }
        }
        let requests = await provider.requests
        XCTAssertEqual(requests.map(\.url), [registrationURL])
    }

    func testRefreshRetainsPreviousTokenWhenOmittedAndUsesRotatedTokenNextTime() async throws {
        let config = ConnectorOAuthConfig(authorizationURL: authorizationURL, tokenURL: tokenURL,
                                          registrationURL: registrationURL, scopes: ["read"], kind: .standard, resource: resource)
        var token = ConnectorOAuthToken(accessToken: "old", refreshToken: "old+&=/refresh", expiresAt: .distantPast,
                                        clientID: "registered", clientSecret: nil)
        let provider = Provider([
            .object(["access_token": .string("first"), "token_type": .string("Bearer"), "refresh_token": .string("rotated")]),
            .object(["access_token": .string("second"), "token_type": .string("Bearer")])
        ])
        for expected in ["first", "second"] {
            token = try await ConnectorOAuth.refresh(token, config: config, send: { try await provider.send($0) })
            XCTAssertEqual(token.accessToken, expected)
            XCTAssertEqual(token.refreshToken, "rotated")
        }
        let requests = await provider.requests
        XCTAssertEqual(requests.map(\.url), [tokenURL, tokenURL])
        let bodies = try requests.map(body)
        XCTAssertEqual(bodies.map { $0["refresh_token"] }, ["old+&=/refresh", "rotated"])
        for fields in bodies {
            XCTAssertEqual(fields["resource"], resource.absoluteString)
            XCTAssertEqual(fields["grant_type"], "refresh_token")
            XCTAssertEqual(fields["client_id"], "registered")
            XCTAssertNil(fields["code_verifier"])
        }
    }

    func testSlackRequestsOnlyUserScopesAndNeverUsesABotToken() async throws {
        let config = ConnectorOAuthConfig(authorizationURL: authorizationURL, tokenURL: tokenURL, clientID: "app",
                                          scopes: ["channels:read", "chat:write"], kind: .slack)
        let url = try ConnectorOAuth.authorizationURL(config, clientID: "app", redirect: ConnectorOAuth.slackRedirectURI,
                                                      state: "nonce", verifier: "verifier")
        let params = try fields(url)
        XCTAssertEqual(params["user_scope"], "channels:read,chat:write")
        XCTAssertNil(params["scope"])
        XCTAssertEqual(params["redirect_uri"], "http://localhost:51869/callback")
        let user: MCPValue = .object(["token_type": .string("user"), "access_token": .string("user-access"),
                                     "refresh_token": .string("user-refresh"), "expires_in": .number(3600),
                                     "scope": .string("chat:write,channels:read")])
        var response: [String: MCPValue] = ["ok": .bool(true), "token_type": .string("bot"), "access_token": .string("bot-access")]
        XCTAssertThrowsError(try ConnectorOAuth.parseToken(.object(response), config: config, clientID: "app",
                                                           secret: nil, previousRefresh: nil))
        response["authed_user"] = user
        let token = try ConnectorOAuth.parseToken(.object(response), config: config, clientID: "app", secret: nil, previousRefresh: nil)
        XCTAssertEqual(token.accessToken, "user-access")
        XCTAssertEqual(token.refreshToken, "user-refresh")
        let refreshed = try await ConnectorOAuth.refresh(token, config: config) { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertFalse(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("client_secret"))
            return .object(["ok": .bool(true), "token_type": .string("user"), "access_token": .string("new-user"),
                            "refresh_token": .string("new-refresh")])
        }
        XCTAssertEqual(refreshed.accessToken, "new-user")
        XCTAssertEqual(refreshed.refreshToken, "new-refresh")
    }

    func testWrongHostPathStateDuplicateCodeAndIssuerNeverReturnAGrant() throws {
        let callback = ConnectorOAuthBrowser.Callback(host: "127.0.0.1:50000", clientID: "registered", state: "nonce",
                                                      issuer: issuer.absoluteString, authorizationURL: authorizationURL)
        func result(_ query: String, path: String = "/callback", host: String = "127.0.0.1:50000") -> Result<ConnectorOAuthBrowser.Grant, Error>? {
            callback.result(for: "GET \(path)?\(query) HTTP/1.1\r\nHost: \(host)\r\n\r\n")
        }
        let good = "code=code&state=nonce&iss=https://provider.example"
        XCTAssertEqual(try result(good)?.get().code, "code")
        XCTAssertNil(result(good, path: "/"))
        XCTAssertNil(result(good, host: "other.example"))
        XCTAssertNil(result(good + "&state=nonce"))
        XCTAssertNil(result(good + "&code=another"))
        XCTAssertNil(result("state=wrong&error=access_denied"))
        XCTAssertNil(result("code=other&state=wrong"))
        for query in ["state=nonce&code=code", "state=nonce&code=code&iss=https://other.example", good + "&iss=https://other.example"] {
            XCTAssertThrowsError(try result(query)?.get()) { XCTAssertEqual($0 as? ConnectorOAuthError, .issuer) }
        }
        XCTAssertThrowsError(try result("state=nonce&error=access_denied&iss=https://provider.example")?.get()) {
            XCTAssertEqual($0 as? ConnectorOAuthError, .denied)
        }
    }

    func testPersonalModeMismatchRequiresGoogleAndAValidCallbackAndNeverEchoesDetails() throws {
        let google = try XCTUnwrap(ConnectorService.gmail.configuration())
        func result(_ endpoint: URL, state: String = "nonce",
                    extra: String = "") -> Result<ConnectorOAuthBrowser.Grant, Error>? {
            let host = "127.0.0.1:50001"
            let callback = ConnectorOAuthBrowser.Callback(host: host, clientID: "installed", state: "nonce",
                                                          issuer: nil, authorizationURL: endpoint)
            let query = "state=\(state)&error=client_user_mismatch&error_description=private-value\(extra)"
            return callback.result(for: "GET /callback?\(query) HTTP/1.1\r\nHost: \(host)\r\n\r\n")
        }
        XCTAssertNil(result(google.authorizationURL, state: "wrong"))
        XCTAssertThrowsError(try result(google.authorizationURL)?.get()) {
            XCTAssertEqual($0 as? ConnectorOAuthError, .googleAccountMismatch)
            XCTAssertFalse($0.localizedDescription.contains("private-value"))
        }
        XCTAssertThrowsError(try result(authorizationURL)?.get()) {
            XCTAssertEqual($0 as? ConnectorOAuthError, .denied)
        }
        XCTAssertThrowsError(try result(google.authorizationURL, extra: "&iss=https://other.example")?.get()) {
            XCTAssertEqual($0 as? ConnectorOAuthError, .issuer)
        }
    }

    func testRejectedScopesAndMalformedTokensDoNotEchoProviderContent() {
        let config = ConnectorOAuthConfig(authorizationURL: authorizationURL, tokenURL: tokenURL,
                                          clientID: "app", scopes: ["read", "write"], kind: .google)
        for override: [String: MCPValue] in [
            ["scope": .string("read")], ["token_type": .string("other")], ["expires_in": .number(-1)],
            ["error": .string("provider-secret")], ["access_token": .string("a\r\nprovider-secret")]
        ] {
            var fields: [String: MCPValue] = ["access_token": .string("provider-secret"), "token_type": .string("Bearer")]
            fields.merge(override, uniquingKeysWith: { _, new in new })
            XCTAssertThrowsError(try ConnectorOAuth.parseToken(.object(fields), config: config,
                                                               clientID: "app", secret: nil, previousRefresh: nil)) {
                XCTAssertFalse($0.localizedDescription.contains("provider-secret"))
            }
        }
    }

    func testBrowserTimeoutCancellationAndLaunchFailureStopTheAttemptBeforeExchange() async {
        let config = ConnectorOAuthConfig(authorizationURL: authorizationURL, tokenURL: tokenURL,
                                          clientID: "app", scopes: ["read"], kind: .google)
        for expected: ConnectorOAuthError? in [.browser, .expired, nil] {
            let opened = expectation(description: "browser requested")
            let task = Task {
                try await ConnectorOAuth.signIn(config, send: { _ in
                    XCTFail("Unexpected credential exchange")
                    return .null
                }, openBrowser: { _ in
                    opened.fulfill()
                    if expected == nil {
                        // Cancellation must terminate the attempt even during application launch.
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                    } else {
                        await Task.yield()
                    }
                    return expected != .browser
                }, timeout: expected == .expired ? 0.35 : 5)
            }
            await fulfillment(of: [opened], timeout: 2)
            if expected == nil { task.cancel() }
            do {
                _ = try await task.value
                XCTFail("Unexpected grant")
            } catch {
                if let expected { XCTAssertEqual(error as? ConnectorOAuthError, expected) }
                else { XCTAssertTrue(error is CancellationError) }
            }
        }
    }
}
