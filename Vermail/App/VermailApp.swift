import AppKit
import Darwin
import MailCore
import MailStorage
import SwiftUI

@main
struct VermailApp: App {
    @NSApplicationDelegateAdaptor(VermailLaunchDelegate.self) private var launchDelegate
    @State private var viewModel: MainWindowViewModel

    init() {
        let fallbackRoot = FileManager.default.temporaryDirectory
            .appending(path: "VermailFallback", directoryHint: .isDirectory)
        let database: MailDatabase
        do {
            let root = try MailStorage.defaultRootDirectory()
            try StorageBootstrap.adoptFallbackMailbox(into: root, fallbackRoot: fallbackRoot)
            database = try MailStorage.open(rootDirectory: root)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = String(localized: "Vermail Could Not Open Its Mail Database")
            alert.informativeText = String(
                // swiftlint:disable:next line_length
                localized: "No mail will be downloaded until the storage problem is fixed. \(error.localizedDescription)"
            )
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.runModal()
            exit(EXIT_FAILURE)
        }

        let accountStore = AccountStore()
        let secretStore = KeychainSecretStore()
        let identityStore = ComposeIdentityStore()
        let preferencesStore = AppPreferencesStore()
        let oauthRegistry = OAuthClientRegistry.live()
        let oauthTokens = OAuthTokenManager(secretStore: secretStore, registry: oauthRegistry)
        let oauthAuthorization = OAuthAuthorizationService(registry: oauthRegistry, tokenManager: oauthTokens)
        let syncEngine = MailSyncEngine(
            database: database,
            secretStore: secretStore,
            oauthTokens: oauthTokens
        )
        let sendService = MailSendService(
            database: database,
            secretStore: secretStore,
            oauthTokens: oauthTokens
        )
        _viewModel = State(initialValue: MainWindowViewModel(
            database: database,
            accountStore: accountStore,
            syncEngine: syncEngine,
            identityStore: identityStore,
            sendService: sendService,
            secretStore: secretStore,
            oauthAuthorizationService: oauthAuthorization,
            preferencesStore: preferencesStore,
            systemServices: .live(preferences: preferencesStore)
        ))
    }

    var body: some Scene {
        WindowGroup {
            MainWindowView(viewModel: viewModel)
                .environment(viewModel.preferencesStore)
                .task {
                    await AppUpdateController.shared.checkIfDue(store: viewModel.preferencesStore)
                    let center = NotificationCenter.default
                    for await _ in center.notifications(named: NSApplication.didBecomeActiveNotification) {
                        viewModel.applyDockBadge()
                        await AppUpdateController.shared.checkIfDue(store: viewModel.preferencesStore)
                    }
                }
        }
        .defaultSize(width: 1200, height: 760)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Vermail") {
                    AboutWindowPresenter.shared.show()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Message") {
                    viewModel.openCompose(.newMessage)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(viewModel.accounts.filter(\.isEnabled).isEmpty)
            }
            CommandMenu("Message") {
                Button("Reply") {
                    viewModel.openCompose(.reply)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(viewModel.selectedMessage == nil)

                Button("Reply All") {
                    viewModel.openCompose(.replyAll)
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(viewModel.selectedMessage == nil)

                Button("Forward") {
                    viewModel.openCompose(.forward)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(viewModel.selectedMessage == nil)

                Divider()

                Button("Archive") {
                    let ids = viewModel.idsForListActions()
                    guard !ids.isEmpty else { return }
                    Task { await viewModel.move(ids: ids, to: .archive) }
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(viewModel.idsForListActions().isEmpty)

                Button("Delete") {
                    let ids = viewModel.idsForListActions()
                    guard !ids.isEmpty else { return }
                    viewModel.requestDelete(ids)
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(viewModel.idsForListActions().isEmpty)
            }
            CommandGroup(replacing: .help) {
                Button("Vermail Help") {
                    HelpWindowPresenter.shared.show()
                }
                .keyboardShortcut("?", modifiers: .command)
            }
        }

        Settings {
            SettingsView(viewModel: viewModel)
                .environment(viewModel.preferencesStore)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 920, height: 640)
    }
}

final class VermailLaunchDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_: Notification) {
        guard CommandLine.arguments.contains("--foreground") else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}
