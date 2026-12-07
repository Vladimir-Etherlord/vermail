import Foundation
import MailCore
import Testing
@testable import Vermail

struct OAuthServiceTests {
    @Test func refreshesAndStoresAnExpiredAccessToken() async throws {
        let account = MailAccount(
            displayName: "Gmail",
            emailAddress: "user@gmail.com",
            incomingProtocol: .imap
        )
        let secrets = InMemorySecretStore()
        await secrets.saveSecret("expired", for: account.id, kind: .oauthAccessToken)
        await secrets.saveSecret("refresh-1", for: account.id, kind: .oauthRefreshToken)
        await secrets.saveSecret("1", for: account.id, kind: .oauthAccessTokenExpiresAt)

        let registration = OAuthClientRegistration(
            configuration: OAuthConfigurationCatalog.gmail,
            clientID: "client-id",
            redirectURI: "com.etherlord.vermail.oauth:/callback"
        )
        let endpoint = OAuthTokenEndpointClient { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            #expect(body.contains("grant_type=refresh_token"))
            #expect(body.contains("refresh_token=refresh-1"))
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: 200,
                      httpVersion: nil,
                      headerFields: nil
                  )
            else {
                throw OAuthServiceError.tokenRequestFailed
            }
            return (
                Data(#"{"access_token":"fresh","refresh_token":"refresh-2","expires_in":3600}"#.utf8),
                response
            )
        }
        let manager = OAuthTokenManager(
            secretStore: secrets,
            registry: OAuthClientRegistry(registrations: [.gmail: registration]),
            endpoint: endpoint
        )

        #expect(try await manager.accessToken(for: account) == "fresh")
        #expect(await secrets.readSecret(for: account.id, kind: .oauthAccessToken) == "fresh")
        #expect(await secrets.readSecret(for: account.id, kind: .oauthRefreshToken) == "refresh-2")
    }

    @Test func authorizationCodeExchangeUsesPKCEVerifier() async throws {
        let registration = OAuthClientRegistration(
            configuration: OAuthConfigurationCatalog.outlook,
            clientID: "outlook-client",
            redirectURI: "com.etherlord.vermail.oauth:/callback"
        )
        let endpoint = OAuthTokenEndpointClient { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            #expect(body.contains("code=authorization-code"))
            #expect(body.contains("code_verifier=verifier"))
            #expect(body.contains("grant_type=authorization_code"))
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: 200,
                      httpVersion: nil,
                      headerFields: nil
                  )
            else {
                throw OAuthServiceError.tokenRequestFailed
            }
            return (Data(#"{"access_token":"token","expires_in":1800}"#.utf8), response)
        }

        let tokens = try await endpoint.exchangeCode(
            "authorization-code",
            verifier: "verifier",
            registration: registration,
            now: Date(timeIntervalSince1970: 100)
        )
        #expect(tokens.accessToken == "token")
        #expect(tokens.expiresAt == Date(timeIntervalSince1970: 1900))
    }
}
