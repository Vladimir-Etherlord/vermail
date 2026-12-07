import Foundation
import MailCore

extension MainWindowViewModel {
    func saveAccount(_ draft: AccountDraft) async throws {
        if accounts.isEmpty {
            accounts = try accountStore.loadAccounts()
        }
        accounts = try await settingsService().save(draft, existing: accounts)
        await reloadMessages()
    }

    func deleteAccount(id: UUID) async throws {
        guard !isSyncing else {
            throw AccountSettingsError
                .invalid(String(localized: "Wait for mail checking to finish before deleting the account."))
        }
        let database = database
        accounts = try await settingsService().delete(id: id, existing: accounts) {
            try await database.deleteAccount(id)
        }
        if selectedMessage?.accountID == id {
            selectedMessageIDs = []
            selectedMessageID = nil
            selectedParsedMessage = nil
        }
        await reloadMessages()
    }

    func accountDraft(for account: MailAccount) async throws -> AccountDraft {
        try await settingsService().draft(for: account)
    }

    func storedSecret(for accountID: UUID, kind: AccountSecretKind) async -> String? {
        try? await secretStore.readSecret(for: accountID, kind: kind)
    }

    func canAuthorizeOAuth(emailAddress: String) -> Bool {
        oauthAuthorizationService.canAuthorize(emailAddress: emailAddress)
    }

    func authorizeOAuth(_ draft: AccountDraft) async throws {
        try await oauthAuthorizationService.authorize(
            emailAddress: draft.emailAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            accountID: draft.id
        )
    }

    func oauthAccessToken(for draft: AccountDraft) async throws -> String {
        try await oauthAuthorizationService.accessToken(for: draft.makeAccount())
    }

    private func settingsService() -> AccountSettingsService {
        AccountSettingsService(
            accountStore: accountStore,
            secretStore: secretStore,
            identityStore: identityStore
        )
    }
}
