import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import MailCore
import Security

private struct OAuthBundleCredentials {
    var provider: OAuthProvider
    var clientIDKey: String
    var clientSecretKey: String
}

struct OAuthClientRegistration: Sendable, Equatable {
    var configuration: OAuthConfiguration
    var clientID: String
    var redirectURI: String
    var clientSecret: String = ""

    var callbackScheme: String? {
        URL(string: redirectURI)?.scheme
    }

    /// Desktop clients require this value. It is not a confidential server secret.
    var tokenClientFields: [String: String] {
        var fields = ["client_id": clientID]
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty, !secret.contains("$(") {
            fields["client_secret"] = secret
        }
        return fields
    }
}

struct OAuthClientRegistry: Sendable {
    private let registrations: [OAuthProvider: OAuthClientRegistration]

    init(registrations: [OAuthProvider: OAuthClientRegistration]) {
        self.registrations = registrations
    }

    func registration(for provider: OAuthProvider) -> OAuthClientRegistration? {
        registrations[provider]
    }

    static func live(bundle: Bundle = .main) -> OAuthClientRegistry {
        let redirect = "com.etherlord.vermail.oauth:/callback"
        var registrations: [OAuthProvider: OAuthClientRegistration] = [:]
        let values = [
            OAuthBundleCredentials(
                provider: .gmail,
                clientIDKey: "VermailGmailOAuthClientID",
                clientSecretKey: "VermailGmailOAuthClientSecret"
            ),
            OAuthBundleCredentials(
                provider: .outlook,
                clientIDKey: "VermailOutlookOAuthClientID",
                clientSecretKey: "VermailOutlookOAuthClientSecret"
            ),
        ]
        for value in values {
            let rawClientID = bundle.object(forInfoDictionaryKey: value.clientIDKey) as? String ?? ""
            let rawClientSecret = bundle.object(forInfoDictionaryKey: value.clientSecretKey) as? String ?? ""
            let provider = value.provider
            let clientID = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clientID.isEmpty, !clientID.contains("$(") else { continue }
            registrations[provider] = OAuthClientRegistration(
                configuration: OAuthConfigurationCatalog.configuration(for: provider),
                clientID: clientID,
                redirectURI: redirect,
                clientSecret: rawClientSecret
            )
        }
        return OAuthClientRegistry(registrations: registrations)
    }
}

enum OAuthServiceError: Error, LocalizedError, Equatable {
    case providerUnavailable
    case invalidAuthorizationResponse
    case authorizationRejected(String)
    case missingRefreshToken
    case tokenRequestFailed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .providerUnavailable:
            String(localized: "OAuth sign-in is not configured for this provider.")
        case .invalidAuthorizationResponse:
            String(localized: "The sign-in response was invalid.")
        case let .authorizationRejected(message):
            message
        case .cancelled:
            String(localized: "Sign-in was cancelled.")
        case .missingRefreshToken:
            String(localized: "Sign in again to renew access to this account.")
        case .tokenRequestFailed:
            String(localized: "The provider did not issue an access token.")
        }
    }
}

struct OAuthTokenSet: Sendable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date
}

@MainActor
final class OAuthAuthorizationService: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let registry: OAuthClientRegistry
    private let tokenManager: OAuthTokenManager
    private let endpoint: OAuthTokenEndpointClient
    private var session: ASWebAuthenticationSession?

    init(
        registry: OAuthClientRegistry,
        tokenManager: OAuthTokenManager,
        endpoint: OAuthTokenEndpointClient = OAuthTokenEndpointClient()
    ) {
        self.registry = registry
        self.tokenManager = tokenManager
        self.endpoint = endpoint
    }

    func canAuthorize(emailAddress: String) -> Bool {
        guard let provider = OAuthConfigurationCatalog.provider(forEmailAddress: emailAddress) else { return false }
        return registry.registration(for: provider) != nil
    }

    func accessToken(for account: MailAccount) async throws -> String {
        try await tokenManager.accessToken(for: account)
    }

    func authorize(emailAddress: String, accountID: UUID) async throws {
        guard let provider = OAuthConfigurationCatalog.provider(forEmailAddress: emailAddress),
              let registration = registry.registration(for: provider),
              let callbackScheme = registration.callbackScheme
        else {
            throw OAuthServiceError.providerUnavailable
        }
        if provider == .gmail {
            try await authorizeGmail(
                emailAddress: emailAddress,
                accountID: accountID,
                registration: registration,
                callbackScheme: callbackScheme
            )
            return
        }
        let verifier = Self.randomURLSafeString(byteCount: 32)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomURLSafeString(byteCount: 24)
        let authorizationURL = try makeAuthorizationURL(
            registration: registration,
            emailAddress: emailAddress,
            verifierChallenge: challenge,
            state: state
        )
        let callback = try await startSession(url: authorizationURL, callbackScheme: callbackScheme)
        try await completeAuthorization(
            callback: callback,
            state: state,
            verifier: verifier,
            registration: registration,
            accountID: accountID
        )
    }

    /// Google Desktop clients only accept a loopback redirect. The sign-in sheet uses a private
    /// browser session so an account already signed in elsewhere is not selected automatically.
    private func authorizeGmail(
        emailAddress: String,
        accountID: UUID,
        registration: OAuthClientRegistration,
        callbackScheme: String
    ) async throws {
        let server = OAuthLoopbackServer()
        let port = try await server.start()
        defer { server.stop() }
        var attempt = registration
        attempt.redirectURI = "http://127.0.0.1:\(port)"
        let verifier = Self.randomURLSafeString(byteCount: 32)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomURLSafeString(byteCount: 24)
        let authorizationURL = try makeAuthorizationURL(
            registration: attempt,
            emailAddress: emailAddress,
            verifierChallenge: challenge,
            state: state
        )
        let callback = try await firstResponse(
            from: server,
            redirectURI: attempt.redirectURI,
            authorizationURL: authorizationURL,
            callbackScheme: callbackScheme
        )
        session?.cancel()
        try await completeAuthorization(
            callback: callback,
            state: state,
            verifier: verifier,
            registration: attempt,
            accountID: accountID
        )
    }

    private func firstResponse(
        from server: OAuthLoopbackServer,
        redirectURI: String,
        authorizationURL: URL,
        callbackScheme: String
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OAuthCallbackGate(continuation)
            Task {
                do {
                    let callback = try await server.waitForCallback(redirectURI: redirectURI)
                    gate.resume(returning: callback)
                } catch {
                    gate.resume(throwing: error)
                }
            }
            Task { @MainActor in
                do {
                    let callback = try await self.startSession(
                        url: authorizationURL,
                        callbackScheme: callbackScheme
                    )
                    gate.resume(returning: callback)
                } catch {
                    gate.resume(throwing: error)
                    server.stop()
                }
            }
        }
    }

    private func completeAuthorization(
        callback: URL,
        state: String,
        verifier: String,
        registration: OAuthClientRegistration,
        accountID: UUID
    ) async throws {
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.queryItems?.first(where: { $0.name == "state" })?.value == state
        else {
            throw OAuthServiceError.invalidAuthorizationResponse
        }
        if let error = components.queryItems?.first(where: { $0.name == "error" })?.value {
            if error == "access_denied" {
                throw OAuthServiceError.authorizationRejected(
                    String(
                        // swiftlint:disable:next line_length
                        localized: "Google has not approved Vermail for this account. Add it under Test users on the OAuth consent screen."
                    )
                )
            }
            throw OAuthServiceError.authorizationRejected(error)
        }
        guard let code = components.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw OAuthServiceError.invalidAuthorizationResponse
        }
        let tokens = try await endpoint.exchangeCode(code, verifier: verifier, registration: registration)
        try await tokenManager.save(tokens, accountID: accountID)
    }

    fileprivate func finishAuthentication(url: URL?, error: (any Error)?, gate: OAuthCallbackGate) {
        session = nil
        if let authError = error as? ASWebAuthenticationSessionError, authError.code == .canceledLogin {
            gate.resume(throwing: OAuthServiceError.cancelled)
        } else if let error {
            gate.resume(throwing: error)
        } else if let url {
            gate.resume(returning: url)
        } else {
            gate.resume(throwing: OAuthServiceError.invalidAuthorizationResponse)
        }
    }

    func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }

    private func startSession(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let gate = OAuthCallbackGate(continuation)
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme,
                completionHandler: OAuthSessionEvents.completion(owner: self, gate: gate)
            )
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            self.session = session
            if !session.start() {
                self.session = nil
                gate.resume(throwing: OAuthServiceError.invalidAuthorizationResponse)
            }
        }
    }

    private func makeAuthorizationURL(
        registration: OAuthClientRegistration,
        emailAddress: String,
        verifierChallenge: String,
        state: String
    ) throws -> URL {
        var components = URLComponents(
            url: registration.configuration.authorizationEndpoint,
            resolvingAgainstBaseURL: false
        )
        var items = [
            URLQueryItem(name: "client_id", value: registration.clientID),
            URLQueryItem(name: "code_challenge", value: verifierChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "login_hint", value: emailAddress),
            URLQueryItem(name: "redirect_uri", value: registration.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: registration.configuration.scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
        ]
        if registration.configuration.provider == .gmail {
            items.append(URLQueryItem(name: "access_type", value: "offline"))
        }
        items.append(URLQueryItem(
            name: "prompt",
            value: OAuthSignInPrompt.value(for: registration.configuration.provider)
        ))
        components?.queryItems = items
        guard let url = components?.url else {
            throw OAuthServiceError.invalidAuthorizationResponse
        }
        return url
    }

    private static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The authentication callback arrives on Safari's XPC queue. It must not be MainActor-isolated:
/// Swift would trap before the closure could hop back to the main actor.
private enum OAuthSessionEvents {
    static func completion(
        owner: OAuthAuthorizationService,
        gate: OAuthCallbackGate
    ) -> (URL?, (any Error)?) -> Void {
        { [weak owner] url, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    owner?.finishAuthentication(url: url, error: error, gate: gate)
                }
            }
        }
    }
}

private final class OAuthCallbackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?

    init(_ continuation: CheckedContinuation<URL, Error>) {
        self.continuation = continuation
    }

    func resume(returning url: URL) {
        take()?.resume(returning: url)
    }

    func resume(throwing error: Error) {
        take()?.resume(throwing: error)
    }

    private func take() -> CheckedContinuation<URL, Error>? {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        return continuation
    }
}
