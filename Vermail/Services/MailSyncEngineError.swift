import Foundation
import IMAPKit
import MIMEKit
import POP3Kit

extension MailSyncEngineError {
    static func presenting(_ error: Error) -> Error {
        if let error = error as? IMAPError {
            return imap(error)
        }
        if let error = error as? POP3Error {
            return pop3(error)
        }
        if let error = error as? MIMEError {
            return mime(error)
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
        case .messageTooLarge:
            .server(String(localized: "The message is too large to download."))
        case .replyTooLarge:
            .server(String(localized: "The server response is too large."))
        }
    }

    private static func mime(_ error: MIMEError) -> MailSyncEngineError {
        switch error {
        case .malformedMessage:
            .server(String(localized: "The message could not be read."))
        case .messageTooLarge:
            .server(String(localized: "The message is too large to display."))
        case .nestingTooDeep:
            .server(String(localized: "The message is nested too deeply to display."))
        }
    }
}
