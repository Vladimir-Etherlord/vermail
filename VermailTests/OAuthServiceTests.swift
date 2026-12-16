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
            #expect(!body.contains("client_secret"))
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

    @Test func desktopClientSendsItsClientSecret() async throws {
        let registration = OAuthClientRegistration(
            configuration: OAuthConfigurationCatalog.gmail,
            clientID: "desktop-client",
            redirectURI: "http://127.0.0.1:9",
            clientSecret: "desktop-secret"
        )
        let endpoint = OAuthTokenEndpointClient { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            #expect(body.contains("client_secret=desktop-secret"))
            #expect(body.contains("code_verifier=verifier"))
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
            return (Data(#"{"access_token":"token","expires_in":60}"#.utf8), response)
        }

        _ = try await endpoint.exchangeCode(
            "authorization-code",
            verifier: "verifier",
            registration: registration
        )
    }

    @Test func refreshBodyEncodesCharactersAFormWouldTreatAsSpaces() async throws {
        let registration = OAuthClientRegistration(
            configuration: OAuthConfigurationCatalog.gmail,
            clientID: "desktop-client",
            redirectURI: "http://127.0.0.1:9",
            clientSecret: "sec+ret/="
        )
        let endpoint = OAuthTokenEndpointClient { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            #expect(body.contains("refresh_token=a%2Bb%2Fc%3D"))
            #expect(body.contains("client_secret=sec%2Bret%2F%3D"))
            #expect(!body.contains("+"))
            guard let url = request.url,
                  let response = HTTPURLResponse(
                      url: url,
                      statusCode: 400,
                      httpVersion: nil,
                      headerFields: nil
                  )
            else {
                throw OAuthServiceError.tokenRequestFailed
            }
            let payload = #"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#
            return (Data(payload.utf8), response)
        }

        let error = await #expect(throws: OAuthServiceError.self) {
            try await endpoint.refresh("a+b/c=", registration: registration)
        }
        #expect(error == .authorizationRejected(
            String(localized: "Sign in again to renew access to this account.")
        ))
    }

    @Test func gmailPromptAsksForTheAccountAndConsent() {
        #expect(OAuthSignInPrompt.value(for: .gmail) == "select_account consent")
        #expect(OAuthSignInPrompt.value(for: .outlook) == "select_account")
    }

    @Test func loopbackRequestKeepsTheAuthorizationCode() throws {
        let redirect = "http://127.0.0.1:53682"
        let request = Data("GET /?code=abc&state=xyz HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        let callback = try #require(OAuthLoopbackRequest.callbackURL(in: request, redirectURI: redirect))
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems
        #expect(callback.host == "127.0.0.1")
        #expect(items?.first { $0.name == "code" }?.value == "abc")
        #expect(items?.first { $0.name == "state" }?.value == "xyz")
    }

    @Test func loopbackServerReturnsTheBrowserRedirect() async throws {
        let server = OAuthLoopbackServer()
        let port = try await server.start()
        let redirect = "http://127.0.0.1:\(port)"
        server.prepare(redirectURI: redirect)
        let waiting = Task { try await server.waitForCallback(redirectURI: redirect) }
        guard let callbackURL = URL(string: "\(redirect)/?code=abc&state=xyz") else {
            throw OAuthServiceError.invalidAuthorizationResponse
        }
        _ = try await URLSession.shared.data(from: callbackURL)
        let callback = try await waiting.value
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first { $0.name == "code" }?.value == "abc")
        #expect(items?.first { $0.name == "state" }?.value == "xyz")
        server.stop()
    }
}
