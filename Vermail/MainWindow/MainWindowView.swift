import AppKit
import MailCore
import MailStorage
import SwiftUI

struct MainWindowView: View {
    @Bindable var viewModel: MainWindowViewModel

    var body: some View {
        NavigationSplitView {
            MailboxSidebar(
                accounts: viewModel.accounts,
                unreadCounts: viewModel.unreadCounts,
                syncStates: viewModel.syncStates,
                showsUnifiedFolders: viewModel.preferencesStore.preferences.unifyInboxes,
                selection: mailboxSelectionBinding,
                onEmptyTrash: { viewModel.requestEmptyTrash($0) }
            )
            .navigationSplitViewColumnWidth(min: 190, ideal: 230)
            .toolbar {
                ToolbarItem {
                    Button {
                        Task { await viewModel.refresh() }
                    } label: {
                        if viewModel.isSyncing {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(viewModel.isSyncing || viewModel.accounts.isEmpty)
                    .help("Check for New Mail")
                }
            }
        } content: {
            MessageListColumn(viewModel: viewModel) { requestDelete($0) }
                .navigationTitle(mailboxTitle)
                .navigationSplitViewColumnWidth(min: 290, ideal: 350)
        } detail: {
            VStack(spacing: 0) {
                Divider()
                Group {
                    if let message = viewModel.selectedMessage {
                        MessageDetailView(
                            message: message,
                            parsedMessage: viewModel.selectedParsedMessage,
                            currentFolder: viewModel.selectedMailbox.folder,
                            shouldShowRemoteImageBanner: viewModel.shouldShowRemoteImageBanner,
                            allowRemoteImages: viewModel.isRemoteImagesAllowedForSelectedMessage,
                            onAllowImagesOnce: { viewModel.allowRemoteImagesOnce() },
                            onAllowImagesAlways: { viewModel.allowRemoteImagesAlways() }
                        )
                    } else {
                        ContentUnavailableView("No Message Selected", systemImage: "envelope")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .toolbar {
                MessageToolbar(viewModel: viewModel) {
                    let ids = viewModel.idsForListActions()
                    if !ids.isEmpty {
                        requestDelete(ids)
                    }
                }
            }
        }
        .background(WindowFrameAutosave(name: "VermailMain", iconOnlyToolbar: true))
        .task {
            await viewModel.loadInitialData()
            viewModel.startSystemServices()
        }
        .alert(
            "Something Went Wrong",
            isPresented: Binding(
                get: { viewModel.lastError != nil },
                set: {
                    if !$0 {
                        viewModel.lastError = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: viewModel.lastError ?? "")
        }
        .alert("Delete Messages?", isPresented: deletePresented) {
            Button("Delete", role: .destructive) {
                let ids = viewModel.pendingDeleteIDs
                viewModel.pendingDeleteIDs = []
                viewModel.isDeleteConfirmationPresented = false
                Task { await viewModel.delete(ids: ids) }
            }
            Button("Cancel", role: .cancel) {
                viewModel.cancelPendingDelete()
            }
        } message: {
            Text("This moves the selected messages to the Trash. Messages already in the Trash are deleted.")
        }
        .alert("Empty Trash?", isPresented: emptyTrashPresented) {
            Button("Empty Trash", role: .destructive) {
                let mailbox = viewModel.pendingEmptyTrash
                viewModel.pendingEmptyTrash = nil
                viewModel.isEmptyTrashConfirmationPresented = false
                guard let mailbox else { return }
                Task { await viewModel.emptyTrash(mailbox) }
            }
            Button("Cancel", role: .cancel) {
                viewModel.pendingEmptyTrash = nil
            }
        } message: {
            Text("This permanently deletes every message in this Trash.")
        }
    }

    private var mailboxTitle: String {
        let name = String(localized: viewModel.selectedMailbox.folder.title)
        let count = viewModel.messageCounts.count(for: viewModel.selectedMailbox)
        return "\(name) (\(count.formatted()))"
    }

    private var mailboxSelectionBinding: Binding<Mailbox?> {
        Binding(
            get: { viewModel.selectedMailbox },
            set: { newValue in
                guard let newValue else { return }
                Task { await viewModel.selectMailbox(newValue) }
            }
        )
    }

    private var deletePresented: Binding<Bool> {
        // The alert clears `isPresented` before the Delete button runs. Keep the ids until that button copies them.
        Binding(
            get: { viewModel.isDeleteConfirmationPresented },
            set: { viewModel.isDeleteConfirmationPresented = $0 }
        )
    }

    private var emptyTrashPresented: Binding<Bool> {
        Binding(
            get: { viewModel.isEmptyTrashConfirmationPresented },
            set: { viewModel.isEmptyTrashConfirmationPresented = $0 }
        )
    }

    private func requestDelete(_ ids: [Int64]) {
        viewModel.requestDelete(ids)
    }
}

/// Unified folders first; per-account folders only make sense once there is more than one account.
private struct MailboxSidebar: View {
    private static let collapsedKey = "vermail.collapsedSidebarSections"

    let accounts: [MailAccount]
    let unreadCounts: UnreadCounts
    let syncStates: [UUID: AccountSyncState]
    let showsUnifiedFolders: Bool
    @Binding var selection: Mailbox?
    var onEmptyTrash: (Mailbox) -> Void
    @State private var collapsedSections = Set(
        UserDefaults.standard.stringArray(forKey: MailboxSidebar.collapsedKey) ?? []
    )

    var body: some View {
        List(selection: $selection) {
            if showsUnifiedFolders {
                mailboxSection(id: "unified", scope: .unified) {
                    Text("All Accounts")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !showsUnifiedFolders || accounts.count > 1 {
                ForEach(accounts) { account in
                    mailboxSection(id: account.id.uuidString, scope: .account(account.id)) {
                        accountTitle(account)
                    }
                }
            }
        }
        .background(SidebarPlainSelection())
    }

    private func mailboxSection(
        id: String,
        scope: Mailbox.Scope,
        @ViewBuilder label: () -> some View
    ) -> some View {
        let collapsed = collapsedSections.contains(id)
        return Section {
            if !collapsed {
                folderRows(scope: scope)
            }
        } header: {
            Button {
                toggleSection(id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    label()
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func toggleSection(_ id: String) {
        if collapsedSections.contains(id) {
            collapsedSections.remove(id)
        } else {
            collapsedSections.insert(id)
        }
        UserDefaults.standard.set(collapsedSections.sorted(), forKey: Self.collapsedKey)
    }

    private func accountTitle(_ account: MailAccount) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(AccountAppearance.color(named: account.details?.colorName))
                .frame(width: 8, height: 8)
            Text(verbatim: account.displayName)
            if case .syncing = syncStates[account.id] {
                ProgressView()
                    .controlSize(.mini)
            } else if case let .error(message) = syncStates[account.id] {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .help(message)
            }
        }
    }

    private func folderRows(scope: Mailbox.Scope) -> some View {
        ForEach(MailFolderKind.allCases, id: \.self) { folder in
            let mailbox = Mailbox(folder: folder, scope: scope)
            let unread = unreadCounts.count(for: mailbox)
            Label {
                Text(folder.title)
            } icon: {
                Image(systemName: folder.systemImage)
            }
            .badge(unread)
            .tag(mailbox)
            .listRowBackground(SidebarFolderBackground(isSelected: selection == mailbox))
            .contextMenu {
                if folder == .trash {
                    Button("Empty Trash", role: .destructive) {
                        onEmptyTrash(mailbox)
                    }
                }
            }
        }
    }
}

/// A step away from the sidebar color: darker on a light panel, lighter on a dark one.
private struct SidebarFolderBackground: View {
    var isSelected: Bool

    var body: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Self.fill)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
        }
    }

    private static let fill = Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
        var base = NSColor.underPageBackgroundColor
        appearance.performAsCurrentDrawingAppearance {
            base = NSColor.underPageBackgroundColor.usingColorSpace(.sRGB) ?? base
        }
        return SidebarSelectionColor.fill(against: base)
    }))
}

enum SidebarSelectionColor {
    /// Enough to read as a bar, still a shade of the panel rather than a second color.
    static let shift: CGFloat = 0.10

    static func fill(against base: NSColor) -> NSColor {
        let color = base.usingColorSpace(.sRGB) ?? base
        let channels = channels(of: color)
        let luminance = (0.2126 * channels.red) + (0.7152 * channels.green) + (0.0722 * channels.blue)
        let delta: CGFloat = luminance >= 0.5 ? -shift : shift
        return NSColor(
            srgbRed: clamp(channels.red + delta),
            green: clamp(channels.green + delta),
            blue: clamp(channels.blue + delta),
            alpha: channels.alpha
        )
    }

    private struct Channels {
        var red: CGFloat
        var green: CGFloat
        var blue: CGFloat
        var alpha: CGFloat
    }

    private static func channels(of color: NSColor) -> Channels {
        let converted = color.usingColorSpace(.sRGB) ?? color
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        converted.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return Channels(red: red, green: green, blue: blue, alpha: alpha)
    }

    private static func clamp(_ value: CGFloat) -> CGFloat {
        min(1, max(0, value))
    }
}

/// SwiftUI repaints the accent selection after each update, so the plain style is put back during layout.
private struct SidebarPlainSelection: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        AssistView(frame: .zero)
    }

    func updateNSView(_: NSView, context _: Context) {}

    final class AssistView: NSView {
        override func layout() {
            super.layout()
            guard let table = Self.enclosingTable(from: self) else { return }
            if table.selectionHighlightStyle != .none {
                table.selectionHighlightStyle = .none
            }
        }

        private static func enclosingTable(from view: NSView) -> NSTableView? {
            var current: NSView? = view
            while let next = current {
                let found = tables(in: next)
                if found.count == 1 {
                    return found[0]
                }
                current = next.superview
            }
            return nil
        }

        private static func tables(in view: NSView) -> [NSTableView] {
            var found: [NSTableView] = []
            if let table = view as? NSTableView {
                found.append(table)
            }
            for subview in view.subviews {
                found.append(contentsOf: tables(in: subview))
            }
            return found
        }
    }
}
