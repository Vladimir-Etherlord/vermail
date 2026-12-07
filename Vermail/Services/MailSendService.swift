import Foundation
import MailCore
import MailStorage
import MailTransport
import SMTPKit

protocol OutgoingMailTransport: Sendable {
    func send(_ message: SMTPMessage) async throws
}

enum MailSendError: Error, LocalizedError, Equatable {
    case missingOutgoingServer
    case missingCredentials
    case noRecipients
    case sentButNotSaved(String)
    case serverMailboxMissing

    var errorDescription: String? {
        switch self {
        case .missingOutgoingServer:
            String(localized: "Outgoing server settings are missing.")
        case .missingCredentials:
            String(localized: "Missing outgoing password or token.")
        case .noRecipients:
            String(localized: "Enter at least one recipient.")
        case let .sentButNotSaved(details):
            String(
                // swiftlint:disable:next line_length
                localized: "The message was sent, but its local Sent copy could not be saved. Do not send it again. \(details)"
            )
        case .serverMailboxMissing:
            String(localized: "The matching server mailbox is unavailable.")
        }
    }
}

struct SMTPOutgoingTransport: OutgoingMailTransport {
    let account: MailAccount
    let secretStore: any AccountSecretStore
    let oauthTokens: any OAuthTokenProviding

    func send(_ message: SMTPMessage) async throws {
        guard let server = account.outgoingServer else {
            throw MailSendError.missingOutgoingServer
        }
        let client = SMTPClient(
            configuration: TransportConfiguration(
                host: server.host,
                port: server.port,
                security: connectionSecurity(server.security),
                allowsInvalidCertificates: account.allowsInvalidCertificates
            )
        )
        do {
            try await client.connect()
            if server.requiresAuthentication, server.authentication != .none {
                let credentials = try await credentials(for: server.authentication)
                try await client.authenticate(credentials: credentials, method: smtpMethod(server.authentication))
            }
            try await client.send(message)
            await client.close()
        } catch {
            await client.close()
            throw error
        }
    }

    private func credentials(for method: ServerAuthenticationMethod) async throws -> SMTPCredentials {
        if method == .xoauth2 {
            let token = try await oauthTokens.accessToken(for: account)
            return SMTPCredentials(username: account.outgoingLogin, oauthBearerToken: token)
        }
        guard let password = try await secretStore.readSecret(for: account.id, kind: .outgoingPassword),
              !password.isEmpty
        else {
            throw MailSendError.missingCredentials
        }
        return SMTPCredentials(username: account.outgoingLogin, password: password)
    }

    private func connectionSecurity(_ security: ServerSecurity) -> ConnectionSecurity {
        switch security {
        case .none: .none
        case .ssl: .ssl
        case .startTLS: .startTLS
        }
    }

    private func smtpMethod(_ method: ServerAuthenticationMethod) -> SMTPAuthenticationMethod {
        switch method {
        case .plain: .plain
        case .cramMD5: .cramMD5
        case .xoauth2: .xoauth2
        case .login, .userPassword, .apop, .none: .login
        }
    }
}

struct MailSendService: Sendable {
    typealias ServerAppender = @Sendable (
        _ data: Data,
        _ folder: MailFolderKind,
        _ replacing: String?,
        _ account: MailAccount
    ) async throws -> RemoteMessageRef

    private let database: MailDatabase
    private let makeTransport: @Sendable (MailAccount) -> any OutgoingMailTransport
    private let appendToServer: ServerAppender?

    init(
        database: MailDatabase,
        secretStore: any AccountSecretStore,
        oauthTokens: (any OAuthTokenProviding)? = nil
    ) {
        self.database = database
        let tokens = oauthTokens ?? OAuthTokenManager(secretStore: secretStore, registry: .live())
        let fetcherFactory = DefaultMailFetcherFactory(oauthTokens: tokens)
        makeTransport = { account in
            SMTPOutgoingTransport(account: account, secretStore: secretStore, oauthTokens: tokens)
        }
        appendToServer = { data, folder, replacing, account in
            let (fetcher, cleanup) = try await fetcherFactory.makeFetcher(for: account, secretStore: secretStore)
            do {
                let boxes = try await fetcher.remoteMailboxes()
                guard let mailbox = boxes.first(where: { $0.folder == folder }),
                      let appended = try await fetcher.appendMessage(data, to: mailbox)
                else {
                    throw MailSendError.serverMailboxMissing
                }
                if let replacing, replacing.contains("\u{1}") {
                    try await fetcher.deleteMessages([RemoteMessageRef(uid: replacing, size: 0)])
                }
                await cleanup()
                return appended
            } catch {
                await cleanup()
                throw MailSyncEngineError.presenting(error)
            }
        }
    }

    init(
        database: MailDatabase,
        makeTransport: @escaping @Sendable (MailAccount) -> any OutgoingMailTransport,
        appendToServer: ServerAppender? = nil
    ) {
        self.database = database
        self.makeTransport = makeTransport
        self.appendToServer = appendToServer
    }

    func send(
        draft: ComposeDraft,
        account: MailAccount,
        identity: MailIdentity,
        signature: String
    ) async throws -> StoredMessage? {
        guard let message = ComposeMessageBuilder.smtpMessage(
            draft: draft,
            identity: identity,
            signature: signature
        ) else {
            throw MailSendError.noRecipients
        }
        try await makeTransport(account).send(message)
        do {
            if account.incomingProtocol == .imap {
                if OAuthConfigurationCatalog.provider(forEmailAddress: account.emailAddress) != nil {
                    return nil
                }
                let raw = ComposeMessageBuilder.rawMessage(
                    draft: draft,
                    identity: identity,
                    signature: signature,
                    includeBccHeader: true
                )
                let ref = try await appendToServer?(raw, .sent, nil, account)
                guard let ref else { throw MailSendError.serverMailboxMissing }
                var serverDraft = draft
                serverDraft.remoteUID = ref.uid
                return try await store(
                    draft: serverDraft,
                    identity: identity,
                    signature: signature,
                    folder: .sent
                )
            }
            return try await store(
                draft: draft,
                identity: identity,
                signature: signature,
                folder: .sent
            )
        } catch {
            throw MailSendError.sentButNotSaved(error.localizedDescription)
        }
    }

    func saveDraft(
        draft: ComposeDraft,
        account: MailAccount,
        identity: MailIdentity,
        signature: String
    ) async throws -> StoredMessage {
        if account.incomingProtocol == .imap {
            let raw = ComposeMessageBuilder.rawMessage(
                draft: draft,
                identity: identity,
                signature: signature,
                includeBccHeader: true
            )
            let replacing = draft.remoteUID.contains("\u{1}") ? draft.remoteUID : nil
            guard let ref = try await appendToServer?(raw, .drafts, replacing, account) else {
                throw MailSendError.serverMailboxMissing
            }
            var serverDraft = draft
            serverDraft.remoteUID = ref.uid
            return try await store(
                draft: serverDraft,
                identity: identity,
                signature: signature,
                folder: .drafts
            )
        }
        return try await store(draft: draft, identity: identity, signature: signature, folder: .drafts)
    }

    private func store(
        draft: ComposeDraft,
        identity: MailIdentity,
        signature: String,
        folder: MailFolderKind
    ) async throws -> StoredMessage {
        let raw = ComposeMessageBuilder.rawMessage(
            draft: draft,
            identity: identity,
            signature: signature,
            includeBccHeader: true
        )
        let body = ComposeMessageBuilder.composedBody(draft.body, signature: signature)
        if let existingMessageID = draft.existingMessageID {
            let existing = try await database.messages(withIDs: [existingMessageID]).first
            if let existing, existing.remoteUID != draft.remoteUID {
                try await database.relocateMessage(
                    id: existingMessageID,
                    remoteUID: draft.remoteUID,
                    folder: folder
                )
            }
        }
        return try await database.upsertMessage(
            StoredMessageInput(
                accountID: draft.accountID,
                remoteUID: draft.remoteUID,
                folder: folder,
                subject: draft.subject,
                fromAddress: ComposeMessageBuilder.formatAddress(
                    name: identity.displayName,
                    email: identity.emailAddress
                ),
                toAddresses: draft.to,
                snippet: MessageMetadataExtractor.makeSnippet(plainBody: body, htmlBody: nil),
                receivedAt: Date(),
                isRead: true,
                hasAttachments: !draft.attachments.isEmpty,
                rawSource: raw
            )
        )
    }
}
