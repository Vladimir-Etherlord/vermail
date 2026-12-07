import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import MailCore
import Security

struct OAuthClientRegistration: Sendable, Equatable {
    var configuration: OAuthConfiguration
    var clientID: String
    var redirectURI: String

    var callbackScheme: String? {
        URL(string: redirectURI)?.scheme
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
        let values: [(OAuthProvider, String)] = [
            (.gmail, bundle.object(forInfoDictionaryKey: "VermailGmailOAuthClientID") as? String ?? ""),
            (.outlook, bundle.object(forInfoDictionaryKey: "VermailOutlookOAuthClientID") as? String ?? ""),
        ]
        for (provider, rawClientID) in values {
            let clientID = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clientID.isEmpty, !clientID.contains("$(") else { continue }
            registrations[provider] = OAuthClientRegistration(
                configuration: OAuthConfigurationCatalog.configuration(for: provider),
                clientID: clientID,
                redirectURI: redirect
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

    var errorDescription: String? {
        switch self {
        case .providerUnavailable:
            String(localized: "OAuth sign-in is not configured for this provider.")
        case .invalidAuthorizationResponse:
            String(localized: "The sign-in response was invalid.")
        case let .authorizationRejected(message):
            message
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

private struct OAuthTokenResponse: Decodable {
    var accessToken: String?
    var refreshToken: String?
    var expiresIn: Double?
    var error: String?
    var errorDescription: String?

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case error
        case errorDescription = "error_description"
    }
}

struct OAuthTokenEndpointClient: Sendable {
    typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    var loader: Loader = { request in
        try await URLSession.shared.data(for: request)
    }

    func exchangeCode(
        _ code: String,
        verifier: String,
        registration: OAuthClientRegistration,
        now: Date = .now
    ) async throws -> OAuthTokenSet {
        try await request(
            registration: registration,
            values: [
                "client_id": registration.clientID,
                "code": code,
                "code_verifier": verifier,
                "grant_type": "authorization_code",
                "redirect_uri": registration.redirectURI,
            ],
            now: now
        )
    }

    func refresh(
        _ refreshToken: String,
        registration: OAuthClientRegistration,
        now: Date = .now
    ) async throws -> OAuthTokenSet {
        try await request(
            registration: registration,
            values: [
                "client_id": registration.clientID,
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
            ],
            now: now
        )
    }

    private func request(
        registration: OAuthClientRegistration,
        values: [String: String],
        now: Date
    ) async throws -> OAuthTokenSet {
        var request = URLRequest(url: registration.configuration.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = values.sorted { $0.key < $1.key }.map {
            URLQueryItem(name: $0.key, value: $0.value)
        }
        request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)

        let (data, response) = try await loader(request)
        guard let http = response as? HTTPURLResponse else {
            throw OAuthServiceError.tokenRequestFailed
        }
        let decoded = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        guard (200 ..< 300).contains(http.statusCode),
              let accessToken = decoded.accessToken,
              !accessToken.isEmpty
        else {
            throw OAuthServiceError.authorizationRejected(
                decoded.errorDescription ?? decoded
                    .error ?? String(localized: "The provider rejected the sign-in request.")
            )
        }
        return OAuthTokenSet(
            accessToken: accessToken,
            refreshToken: decoded.refreshToken,
            expiresAt: now.addingTimeInterval(decoded.expiresIn ?? 3600)
        )
    }
}

protocol OAuthTokenProviding: Sendable {
    func accessToken(for account: MailAccount) async throws -> String
}

actor OAuthTokenManager: OAuthTokenProviding {
    private let secretStore: any AccountSecretStore
    private let registry: OAuthClientRegistry
    private let endpoint: OAuthTokenEndpointClient

    init(
        secretStore: any AccountSecretStore,
        registry: OAuthClientRegistry,
        endpoint: OAuthTokenEndpointClient = OAuthTokenEndpointClient()
    ) {
        self.secretStore = secretStore
        self.registry = registry
        self.endpoint = endpoint
    }

    func accessToken(for account: MailAccount) async throws -> String {
        let access = try await secretStore.readSecret(for: account.id, kind: .oauthAccessToken) ?? ""
        let expiryRaw = try await secretStore.readSecret(for: account.id, kind: .oauthAccessTokenExpiresAt)
        let expiry = expiryRaw.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        let isUnexpired = expiry.map { $0.timeIntervalSinceNow > 60 } ?? true
        if !access.isEmpty, isUnexpired {
            return access
        }
        guard let provider = OAuthConfigurationCatalog.provider(forEmailAddress: account.emailAddress),
              let registration = registry.registration(for: provider)
        else {
            throw OAuthServiceError.providerUnavailable
        }
        guard let refresh = try await secretStore.readSecret(for: account.id, kind: .oauthRefreshToken),
              !refresh.isEmpty
        else {
            throw OAuthServiceError.missingRefreshToken
        }
        let tokens = try await endpoint.refresh(refresh, registration: registration)
        try await save(tokens, accountID: account.id, fallbackRefreshToken: refresh)
        return tokens.accessToken
    }

    func save(_ tokens: OAuthTokenSet, accountID: UUID, fallbackRefreshToken: String? = nil) async throws {
        try await secretStore.saveSecret(tokens.accessToken, for: accountID, kind: .oauthAccessToken)
        if let refresh = tokens.refreshToken ?? fallbackRefreshToken, !refresh.isEmpty {
            try await secretStore.saveSecret(refresh, for: accountID, kind: .oauthRefreshToken)
        }
        try await secretStore.saveSecret(
            String(tokens.expiresAt.timeIntervalSince1970),
            for: accountID,
            kind: .oauthAccessTokenExpiresAt
        )
    }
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
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.queryItems?.first(where: { $0.name == "state" })?.value == state
        else {
            throw OAuthServiceError.invalidAuthorizationResponse
        }
        if let error = components.queryItems?.first(where: { $0.name == "error" })?.value {
            throw OAuthServiceError.authorizationRejected(error)
        }
        guard let code = components.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw OAuthServiceError.invalidAuthorizationResponse
        }
        let tokens = try await endpoint.exchangeCode(code, verifier: verifier, registration: registration)
        try await tokenManager.save(tokens, accountID: accountID)
    }

    func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }

    private func startSession(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { [weak self] url, error in
                Task { @MainActor in
                    self?.session = nil
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let url {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: OAuthServiceError.invalidAuthorizationResponse)
                    }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(throwing: OAuthServiceError.invalidAuthorizationResponse)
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
            items.append(URLQueryItem(name: "prompt", value: "consent"))
        } else {
            items.append(URLQueryItem(name: "prompt", value: "select_account"))
        }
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
