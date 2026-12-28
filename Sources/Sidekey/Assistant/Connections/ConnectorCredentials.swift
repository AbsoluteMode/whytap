import Foundation

/// Personal credentials are not editable headers or environment variables.
/// Binding the service to the account prevents a changed manifest from
/// moving a token (including a refresh token) to a different service.
@MainActor
final class ConnectorCredentials {
    typealias Refresh = @Sendable (ConnectorOAuthToken, ConnectorOAuthConfig) async throws -> ConnectorOAuthToken
    private let keys: ProviderKeyStore
    private let refresh: Refresh
    private var pending: [String: Task<String, Error>] = [:]

    init(keys: ProviderKeyStore, refresh: @escaping Refresh = { try await ConnectorOAuth.refresh($0, config: $1) }) {
        self.keys = keys
        self.refresh = refresh
    }

    private func account(_ id: String, _ service: ConnectorService) -> String {
        "connector.oauth.\(service.rawValue).\(id)"
    }

    func contains(_ id: String, _ service: ConnectorService) -> Bool {
        keys.hasKey(account: account(id, service))
    }

    func save(_ token: ConnectorOAuthToken, id: String, service: ConnectorService) throws {
        guard !token.accessToken.isEmpty, token.accessToken.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ConnectorOAuthError.exchange
        }
        let encoded = try JSONEncoder().encode(token)
        try keys.save(String(decoding: encoded, as: UTF8.self), account: account(id, service))
    }

    func remove(_ id: String, _ service: ConnectorService) throws {
        cancel(id)
        try keys.delete(account: account(id, service))
    }

    func cancel(_ id: String) {
        pending.removeValue(forKey: id)?.cancel()
    }

    private func read(_ id: String, _ service: ConnectorService) -> ConnectorOAuthToken? {
        guard let value = keys.read(account: account(id, service)) else { return nil }
        return try? JSONDecoder().decode(ConnectorOAuthToken.self, from: Data(value.utf8))
    }

    func mask(_ id: String, _ service: ConnectorService) -> SourceSecretMask {
        SourceSecretMask(read(id, service)?.privateValues ?? [], rotating: true)
    }

    /// A refresh belongs to the connector, not to an individual concurrent
    /// read. Revocation cancels it synchronously before deleting any keys.
    func bearer(_ id: String, _ service: ConnectorService, mask: SourceSecretMask) async throws -> String {
        try Task.checkCancellation()
        if let existing = pending[id] { return try await existing.value }
        guard let token = read(id, service), !token.accessToken.isEmpty,
              token.accessToken.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw MCPError.unauthorized(status: 401)
        }
        guard let expiry = token.expiresAt, expiry.timeIntervalSinceNow < 60 else { return token.accessToken }
        guard token.refreshToken != nil,
              let config = service.configuration(clientID: token.clientID, clientSecret: token.clientSecret) else {
            throw MCPError.unauthorized(status: 401)
        }
        let task = Task { @MainActor in
            do {
                let next = try await self.refresh(token, config)
                try Task.checkCancellation()
                try self.save(next, id: id, service: service)
                mask.include(next.privateValues)
                return next.accessToken
            } catch is CancellationError { throw MCPError.cancelled }
            catch ConnectorOAuthError.network { throw MCPError.network }
            catch { throw MCPError.unauthorized(status: 401) }
        }
        pending[id] = task
        defer { if pending[id] == task { pending[id] = nil } }
        return try await task.value
    }
}

private extension ConnectorOAuthToken {
    var privateValues: [String] { [accessToken, refreshToken, clientSecret].compactMap { $0 } }
}
