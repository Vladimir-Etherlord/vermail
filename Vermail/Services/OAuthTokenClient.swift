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
        request.httpBody = FormBody.data(from: values)

        let (data, response) = try await loader(request)
        guard let http = response as? HTTPURLResponse else {
            throw OAuthServiceError.tokenRequestFailed
        }
        let decoded = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        guard (200 ..< 300).contains(http.statusCode),
              let accessToken = decoded.accessToken,
              !accessToken.isEmpty
        else {
            throw rejected(decoded)
        }
        return OAuthTokenSet(
            accessToken: accessToken,
            refreshToken: decoded.refreshToken,
            expiresAt: now.addingTimeInterval(decoded.expiresIn ?? 3600)
        )
    }

    private func rejected(_ decoded: OAuthTokenResponse) -> OAuthServiceError {
        if decoded.error == "invalid_grant" || Self.describesExpiredToken(decoded.errorDescription) {
            return .authorizationRejected(
                String(localized: "Sign in again to renew access to this account.")
            )
        }
        let message = decoded.errorDescription ?? decoded.error
        return .authorizationRejected(
            message ?? String(localized: "The provider rejected the sign-in request.")
        )
    }

    private static func describesExpiredToken(_ description: String?) -> Bool {
        guard let description else { return false }
        let text = description.lowercased()
        return text.contains("expired") && text.contains("revoked")
    }
}

/// `URLComponents` leaves "+" intact, and a form body reads that as a space. Google then reports
/// the refresh token as expired.
private enum FormBody {
    static func data(from values: [String: String]) -> Data {
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        let encoded = values.sorted { $0.key < $1.key }.map { key, value in
            "\(escape(key, allowed: allowed))=\(escape(value, allowed: allowed))"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }

    private static func escape(_ value: String, allowed: CharacterSet) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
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
