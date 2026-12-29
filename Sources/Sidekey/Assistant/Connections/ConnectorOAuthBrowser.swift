import Foundation
import Network

/// A single, short-lived sign-in attempt. Register and open the browser only
/// after the OS has bound the callback port on this Mac.
@MainActor
final class ConnectorOAuthBrowser {
    struct Grant {
        let code: String
        let redirect: String
        let clientID: String
    }

    private let openBrowser: @MainActor (URL) async -> Bool
    private let timeout: TimeInterval
    private var listener: NWListener?
    private var continuation: CheckedContinuation<Grant, Error>?
    private var preparation: Task<Void, Never>?
    private var timer: DispatchWorkItem?
    private var connections: [UUID: NWConnection] = [:]
    private var callback: Callback?

    init(openBrowser: @escaping @MainActor (URL) async -> Bool, timeout: TimeInterval) {
        self.openBrowser = openBrowser
        self.timeout = timeout
    }

    func authorize(_ config: ConnectorOAuthConfig, state: String,
                   prepare: @escaping (String) async throws -> (URL, String)) async throws -> Grant {
        try Task.checkCancellation()
        let slack = config.kind == .slack
        let parameters = NWParameters.tcp
        let port = slack ? NWEndpoint.Port(rawValue: ConnectorOAuth.slackRedirectPort)! : .any
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        guard let listener = try? NWListener(using: parameters) else { throw ConnectorOAuthError.browser }
        self.listener = listener
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                listener.stateUpdateHandler = { [weak self] status in
                    Task { @MainActor in
                        guard let self, self.continuation != nil else { return }
                        switch status {
                        case .ready:
                            guard self.preparation == nil, let port = self.listener?.port else { return }
                            let host = "\(slack ? "localhost" : "127.0.0.1"):\(port.rawValue)"
                            self.preparation = Task {
                                do {
                                    try Task.checkCancellation()
                                    let (url, id) = try await prepare("http://\(host)/callback")
                                    try Task.checkCancellation()
                                    self.callback = Callback(host: host, clientID: id, state: state,
                                                             issuer: config.issuer?.absoluteString,
                                                             authorizationURL: config.authorizationURL)
                                    let opened = await self.openBrowser(url)
                                    try Task.checkCancellation()
                                    if !opened { self.finish(.failure(ConnectorOAuthError.browser)) }
                                } catch { self.finish(.failure(error)) }
                            }
                        case .failed, .waiting: self.finish(.failure(ConnectorOAuthError.browser))
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self, self.callback != nil, self.connections.count < 8 else {
                            connection.cancel()
                            return
                        }
                        let id = UUID()
                        self.connections[id] = connection
                        connection.start(queue: .main)
                        self.receive(connection, id: id, data: Data())
                    }
                }
                let timer = DispatchWorkItem { [weak self] in self?.finish(.failure(ConnectorOAuthError.expired)) }
                self.timer = timer
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timer)
                listener.start(queue: .main)
            }
        } onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } }
    }

    private func receive(_ connection: NWConnection, id: UUID, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] next, _, ended, error in
            Task { @MainActor in
                guard let self, let callback = self.callback else { connection.cancel(); return }
                let data = data + (next ?? Data())
                guard data.count <= 16_384, error == nil else { self.close(id); return }
                guard let request = String(data: data, encoding: .utf8), request.contains("\r\n\r\n") else {
                    if ended { self.close(id) } else { self.receive(connection, id: id, data: data) }
                    return
                }
                guard let result = callback.result(for: request) else { self.close(id); return }
                let html = "<!doctype html><meta charset=utf-8><title>Whytap</title><p>You can return to Whytap and close this tab.</p>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n" + html
                self.connections.removeValue(forKey: id)
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                self.finish(result)
            }
        }
    }

    private func close(_ id: UUID) { connections.removeValue(forKey: id)?.cancel() }

    private func finish(_ result: Result<Grant, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        preparation?.cancel()
        preparation = nil
        timer?.cancel()
        timer = nil
        listener?.cancel()
        listener = nil
        callback = nil
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        continuation.resume(with: result)
    }

    struct Callback {
        let host: String
        let clientID: String
        let state: String
        let issuer: String?
        let authorizationURL: URL

        /// Ignore unrelated traffic so a stray browser request can't dismiss
        /// the pending sign-in. Reject an issuer mismatch before any exchange.
        func result(for request: String) -> Result<Grant, Error>? {
            let lines = request.components(separatedBy: "\r\n")
            let line = lines[0].split(separator: " ")
            let hosts = lines.dropFirst().prefix(while: { !$0.isEmpty }).compactMap { header -> String? in
                let parts = header.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, parts[0].lowercased() == "host" else { return nil }
                return parts[1].trimmingCharacters(in: .whitespaces).lowercased()
            }
            guard line.count == 3, line[0] == "GET", line[2].hasPrefix("HTTP/1."), hosts == [host],
                  line[1].hasPrefix("/callback?"),
                  let components = URLComponents(string: String(line[1])), components.fragment == nil,
                  let items = components.queryItems else { return nil }
            let result: Result<Grant, Error>
            do {
                let code = try CalendarPKCE.callback(String(line[1]), expectedState: state)
                result = .success(Grant(code: code, redirect: "http://\(host)/callback", clientID: clientID))
            } catch CalendarConnectionError.denied {
                let errors = items.filter { $0.name == "error" }
                let mismatchedAccount = authorizationURL.host == "accounts.google.com"
                    && errors.count == 1 && errors.first?.value == "client_user_mismatch"
                result = .failure(mismatchedAccount ? ConnectorOAuthError.googleAccountMismatch : .denied)
            } catch { return nil }
            let issuers = items.filter { $0.name == "iss" }
            if issuer != nil || !issuers.isEmpty {
                var origin = URLComponents(url: authorizationURL, resolvingAgainstBaseURL: false)
                origin?.path = ""
                guard issuers.count == 1, let value = issuers.first?.value,
                      value == (issuer ?? origin?.string) else { return .failure(ConnectorOAuthError.issuer) }
            }
            return result
        }
    }
}
