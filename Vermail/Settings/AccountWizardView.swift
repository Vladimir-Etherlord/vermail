import MailCore
import SwiftUI

struct AccountWizardView: View {
    @Bindable var viewModel: MainWindowViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = AccountDraft.makeNew()
    @State private var statusMessage = ""
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var offersAppPassword = false
    @State private var oauthSignedIn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Account")
                .font(.title2.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text("Email")
                    .fontWeight(.semibold)
                TextField(
                    "Email",
                    text: $draft.emailAddress,
                    prompt: Text(verbatim: "name@example.com")
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .labelsHidden()
            }
            HStack {
                TextField("Full Name", text: $draft.displayName)
                Button("Detect Servers") { Task { await detect() } }
                    .disabled(isWorking)
            }
            serverFields
            if offersAppPassword {
                Picker("Sign-In", selection: credentialChoice) {
                    Text("App Password").tag(AccountCredentialChoice.appPassword)
                    Text(verbatim: "OAuth").tag(AccountCredentialChoice.accessToken)
                }
                .pickerStyle(.segmented)
                Text(
                    """
                    Gmail and Outlook can sign in securely in your browser. \
                    An app password remains available as a fallback.
                    """
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if draft.incomingAuthentication == .xoauth2 {
                Button(oauthSignedIn ? "Signed In" : "Sign In with Browser") {
                    Task { await authorizeOAuth() }
                }
                .disabled(isWorking || oauthSignedIn || !viewModel.canAuthorizeOAuth(emailAddress: draft.emailAddress))
            } else {
                SecureField("Password", text: $draft.incomingSecret)
            }
            if !statusMessage.isEmpty {
                Text(verbatim: statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking)
            }
        }
        .padding(20)
        .settingsWindow(minSize: CGSize(width: 560, height: 420), frameAutosaveName: "VermailAccountWizard")
        .alert("Could Not Save", isPresented: errorPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: errorMessage ?? "")
        }
    }

    private var credentialChoice: Binding<AccountCredentialChoice> {
        Binding(
            get: {
                draft.incomingAuthentication == .xoauth2 ? .accessToken : .appPassword
            },
            set: { choice in
                draft = draft.applyingCredentialChoice(choice)
                oauthSignedIn = false
            }
        )
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: {
            if !$0 {
                errorMessage = nil
            }
        })
    }

    private var serverFields: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text("Incoming Protocol")
                    .fontWeight(.semibold)
                IncomingProtocolPicker(draft: $draft)
                    .labelsHidden()
                    .gridCellColumns(2)
            }
            GridRow {
                Text("Incoming Server")
                    .fontWeight(.semibold)
                TextField("Host", text: $draft.incomingHost)
                TextField("Port", value: $draft.incomingPort, format: .number)
                    .frame(width: 70)
            }
            GridRow {
                Text("Outgoing Server")
                    .fontWeight(.semibold)
                TextField("Host", text: $draft.outgoingHost)
                TextField("Port", value: $draft.outgoingPort, format: .number)
                    .frame(width: 70)
            }
        }
    }

    private func detect() async {
        let email = draft.emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.contains("@") else {
            statusMessage = String(localized: "Enter a valid email address.")
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await MailAutoconfigService().configure(
                emailAddress: email,
                preferredIncoming: draft.incomingProtocol
            )
            guard let result else {
                statusMessage = String(localized: "No server settings were found. Enter them manually.")
                return
            }
            draft = draft.applyingDiscovery(result)
            offersAppPassword = draft.incomingAuthentication == .xoauth2 || draft.outgoingAuthentication == .xoauth2
            if draft.incomingUsername.isEmpty {
                draft.incomingUsername = email
            }
            if draft.outgoingUsername.isEmpty {
                draft.outgoingUsername = email
            }
            statusMessage = String(localized: "Server settings were filled in.")
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func save() async {
        if draft.incomingAuthentication == .xoauth2,
           !oauthSignedIn,
           !draft.hasStoredIncomingSecret
        {
            errorMessage = String(localized: "Sign in with your provider before saving the account.")
            return
        }
        isWorking = true
        defer { isWorking = false }
        draft.outgoingSecret = draft.incomingSecret
        draft.displayName = draft.displayName.isEmpty ? draft.emailAddress : draft.displayName
        do {
            try await viewModel.saveAccount(draft)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func authorizeOAuth() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await viewModel.authorizeOAuth(draft)
            oauthSignedIn = true
            draft.hasStoredIncomingSecret = true
            draft.hasStoredOutgoingSecret = true
            statusMessage = String(localized: "Signed in successfully.")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
