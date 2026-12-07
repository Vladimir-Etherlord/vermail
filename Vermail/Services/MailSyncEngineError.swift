import Foundation
import IMAPKit
import POP3Kit

extension MailSyncEngineError {
    static func presenting(_ error: Error) -> Error {
        if let error = error as? IMAPError {
            return imap(error)
        }
        if let error = error as? POP3Error {
            return pop3(error)
        }
        return error
    }

    private static func imap(_ error: IMAPError) -> MailSyncEngineError {
        switch error {
        case .missingPassword, .missingOAuthToken:
            .missingCredentials
        case .notAuthenticated:
            .server(String(localized: "Sign in to the mail server before downloading messages."))
        case .startTLSUnavailable:
            .server(String(localized: "The server does not support STARTTLS."))
        case .messageNotFound:
            .server(String(localized: "The message is no longer on the server."))
        case .uidValidityChanged:
            .server(String(localized: "The mailbox changed on the server. Check for new mail and try again."))
        case .safeExpungeUnavailable:
            .server(String(localized: "This server cannot safely delete the selected messages."))
        case .appendUIDUnavailable:
            .server(String(localized: "This server cannot safely save the message in its mailbox."))
        case let .serverError(text), let .invalidResponse(text):
            .server(text)
        }
    }

    private static func pop3(_ error: POP3Error) -> MailSyncEngineError {
        switch error {
        case .missingPassword, .missingOAuthToken, .missingAPOPChallenge:
            .missingCredentials
        case let .serverError(text), let .invalidResponse(text), let .invalidGreeting(text),
             let .authenticationFailed(text), let .messageNotFound(text):
            .server(text)
        }
    }
}
