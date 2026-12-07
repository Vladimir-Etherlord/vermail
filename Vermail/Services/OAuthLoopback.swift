import Foundation
import MailCore
import Network

enum OAuthSignInPrompt {
    static func value(for provider: OAuthProvider) -> String {
        switch provider {
        case .gmail:
            "select_account consent"
        case .outlook:
            "select_account"
        }
    }
}

enum OAuthLoopbackRequest {
    static func callbackURL(in request: Data, redirectURI: String) -> URL? {
        guard let text = String(data: request, encoding: .isoLatin1),
              let lineEnd = text.range(of: "\r\n")
        else {
            return nil
        }
        let parts = text[..<lineEnd.lowerBound].split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "GET", parts[1].hasPrefix("/"),
              var components = URLComponents(string: redirectURI) else { return nil }
        let target = String(parts[1])
        if let queryStart = target.firstIndex(of: "?") {
            components.percentEncodedQuery = String(target[target.index(after: queryStart)...])
        }
        return components.url
    }

    static func httpResponse(body: String) -> Data {
        let payload = Data(body.utf8)
        let header = """
        HTTP/1.1 200 OK\r
        Content-Type: text/html; charset=utf-8\r
        Content-Length: \(payload.count)\r
        Connection: close\r
        \r

        """
        var response = Data(header.utf8)
        response.append(payload)
        return response
    }
}

/// Receives one Google loopback redirect. Desktop OAuth clients accept this address and reject a private URI scheme.
final class OAuthLoopbackServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "vermail.oauth.loopback")
    private let lock = NSLock()
    private var listener: NWListener?
    private var redirectURI = ""
    private var continuation: CheckedContinuation<URL, Error>?
    private var pending: Result<URL, Error>?
    private var didReportStart = false

    func start() async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                do {
                    let parameters = NWParameters.tcp
                    guard let port = NWEndpoint.Port(rawValue: 0) else {
                        continuation.resume(throwing: OAuthServiceError.invalidAuthorizationResponse)
                        return
                    }
                    parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)
                    let listener = try NWListener(using: parameters)
                    listener.stateUpdateHandler = { [weak self] state in
                        self?.handle(state, listener: listener, continuation: continuation)
                    }
                    listener.newConnectionHandler = { [weak self] connection in
                        self?.receive(connection)
                    }
                    self.listener = listener
                    listener.start(queue: queue)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func prepare(redirectURI: String) {
        lock.lock()
        self.redirectURI = redirectURI
        lock.unlock()
    }

    func waitForCallback(redirectURI: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            self.redirectURI = redirectURI
            if let pending {
                self.pending = nil
                lock.unlock()
                continuation.resume(with: pending)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }

    func stop() {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        queue.async {
            self.listener?.cancel()
            self.listener = nil
        }
        continuation?.resume(throwing: CancellationError())
    }

    private func handle(
        _ state: NWListener.State,
        listener: NWListener,
        continuation: CheckedContinuation<Int, Error>
    ) {
        lock.lock()
        let alreadyReported = didReportStart
        if case .ready = state, listener.port != nil {
            didReportStart = true
        } else if case .failed = state {
            didReportStart = true
        }
        lock.unlock()
        guard !alreadyReported else { return }
        switch state {
        case .ready:
            guard let port = listener.port else { return }
            continuation.resume(returning: Int(port.rawValue))
        case let .failed(error):
            continuation.resume(throwing: error)
        default:
            break
        }
    }

    private func receive(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                finish(buffer, connection: connection)
                return
            }
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            read(connection, buffer: buffer)
        }
    }

    private func finish(_ request: Data, connection: NWConnection) {
        lock.lock()
        let redirectURI = redirectURI
        lock.unlock()
        let callback = OAuthLoopbackRequest.callbackURL(in: request, redirectURI: redirectURI)
        let body = """
        <!DOCTYPE html><html><body><p>\(Self.successMessage)</p></body></html>
        """
        connection.send(
            content: OAuthLoopbackRequest.httpResponse(body: body),
            completion: .contentProcessed { [weak self] _ in
                connection.cancel()
                if let callback {
                    self?.resume(with: .success(callback))
                }
            }
        )
    }

    private func resume(with result: Result<URL, Error>) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        if continuation == nil {
            pending = result
        }
        lock.unlock()
        continuation?.resume(with: result)
    }

    private static var successMessage: String {
        String(localized: "You are signed in. You can close this window and return to Vermail.")
    }
}
