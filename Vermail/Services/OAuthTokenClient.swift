import Foundation
import MailCore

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
            values: registration.tokenClientFields.merging([
                "code": code,
                "code_verifier": verifier,
                "grant_type": "authorization_code",
                "redirect_uri": registration.redirectURI,
            ]) { _, new in new },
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
            values: registration.tokenClientFields.merging([
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
            ]) { _, new in new },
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
