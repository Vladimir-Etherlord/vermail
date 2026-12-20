import AppKit
import MailCore
import MailStorage
import SwiftUI

/// Folder title, New Message, and the unread filter share the list column's toolbar.
struct MessageListColumn: View {
    @Bindable var viewModel: MainWindowViewModel
    var requestDelete: ([Int64]) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            messageList
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .searchable(text: searchBinding, placement: .toolbar)
        .toolbar { mailboxToolbar }
    }

    @ToolbarContentBuilder
    private var mailboxToolbar: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("New Message", systemImage: "square.and.pencil") {
                viewModel.openCompose(.newMessage)
            }
            .labelStyle(.iconOnly)
            .help("New Message")
            .disabled(viewModel.accounts.filter(\.isEnabled).isEmpty)

            Toggle(isOn: Binding(
                get: { viewModel.showUnreadOnly },
                set: { value in Task { await viewModel.setShowUnreadOnly(value) } }
            )) {
                Label(
                    "Unread Only",
                    systemImage: viewModel.showUnreadOnly
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "line.3.horizontal.decrease.circle"
                )
            }
            .toggleStyle(.button)
            .labelStyle(.iconOnly)
            .help("Show Unread Messages Only")
        }
    }

    private var searchBinding: Binding<String> {
        Binding(
            get: { viewModel.searchQuery },
            set: { viewModel.updateSearchQuery($0) }
        )
    }

    private var messageSelectionBinding: Binding<Set<Int64>> {
        Binding(
            get: { viewModel.selectedMessageIDs },
            set: { viewModel.applyMessageSelection($0) }
        )
    }

    @ViewBuilder
    private var messageList: some View {
        if viewModel.messages.isEmpty {
            if !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView.search(text: viewModel.searchQuery)
            } else {
                ContentUnavailableView("No Messages", systemImage: "tray")
            }
        } else {
            List(viewModel.messages, selection: messageSelectionBinding) { message in
                MessageRowView(
                    message: message,
                    accountColor: accountMarkerColor(for: message.accountID),
                    showAvatar: viewModel.preferencesStore.preferences.showAvatars,
                    showPreview: viewModel.preferencesStore.preferences.showMessagePreview
                )
                .tag(message.id)
                .listRowBackground(
                    MessageSelectionBackground(
                        isSelected: viewModel.selectedMessageIDs.contains(message.id)
                    )
                )
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        Task { await viewModel.toggleRead(ids: [message.id]) }
                    } label: {
                        Label(
                            message.isRead ? "Mark as Unread" : "Mark as Read",
                            systemImage: message.isRead ? "envelope.badge" : "envelope.open"
                        )
                    }
                    .tint(.blue)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        requestDelete([message.id])
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }

                    Button {
                        Task { await viewModel.move(ids: [message.id], to: .archive) }
                    } label: {
                        Label("Archive", systemImage: "archivebox")
                    }
                    .tint(.indigo)
                }
            }
            .contextMenu(forSelectionType: Int64.self) { ids in
                MessageSelectionMenu(viewModel: viewModel, ids: ids, requestDelete: requestDelete)
            } primaryAction: { ids in
                if let id = viewModel.focusedMessageID(in: ids) {
                    viewModel.openMessageWindow(id)
                }
            }
            .onDeleteCommand {
                requestDelete(viewModel.idsForListActions())
            }
            .environment(\.defaultMinListRowHeight, rowHeight)
            .background(TableRowHeightRefresher(signature: listHeightSignature))
        }
    }

    private var rowHeight: CGFloat {
        MessageRowView.minimumHeight(
            showsPreview: viewModel.preferencesStore.preferences.showMessagePreview
        )
    }

    private var listHeightSignature: Int {
        var hasher = Hasher()
        hasher.combine(viewModel.messages.count)
        hasher.combine(viewModel.messages.first?.id)
        hasher.combine(viewModel.preferencesStore.preferences.showMessagePreview)
        return hasher.finalize()
    }

    private func accountMarkerColor(for accountID: UUID) -> Color? {
        guard case .unified = viewModel.selectedMailbox.scope, viewModel.accounts.count > 1,
              let account = viewModel.accounts.first(where: { $0.id == accountID })
        else {
            return nil
        }
        return AccountAppearance.color(named: account.details?.colorName)
    }
}

private struct MessageSelectionMenu: View {
    @Bindable var viewModel: MainWindowViewModel
    var ids: Set<Int64>
    var requestDelete: ([Int64]) -> Void

    var body: some View {
        Button(anyUnread ? "Mark as Read" : "Mark as Unread") {
            Task { await viewModel.toggleRead(ids: orderedIDs) }
        }
        if let draft = singleDraft {
            Button("Edit Draft") {
                Task {
                    await viewModel.selectMessage(draft.id)
                    viewModel.openCompose(.editDraft)
                }
            }
        }
        replyButtons
        Button("Archive") {
            Task { await viewModel.move(ids: orderedIDs, to: .archive) }
        }
        moveMenu
        Divider()
        Button("Delete", role: .destructive) {
            requestDelete(orderedIDs)
        }
    }

    @ViewBuilder
    private var replyButtons: some View {
        if let replyID {
            Button("Reply") {
                compose(.reply, id: replyID)
            }
            Button("Reply All") {
                compose(.replyAll, id: replyID)
            }
            Button("Forward") {
                compose(.forward, id: replyID)
            }
        }
    }

    private var moveMenu: some View {
        Menu("Move to Folder") {
            ForEach(MailFolderKind.allCases, id: \.self) { folder in
                if folder != .allMail {
                    Button {
                        Task { await viewModel.move(ids: orderedIDs, to: folder) }
                    } label: {
                        Text(folder.title)
                    }
                }
            }
        }
    }

    private var orderedIDs: [Int64] {
        let ordered = viewModel.messages.map(\.id).filter { ids.contains($0) }
        return ordered.isEmpty ? Array(ids) : ordered
    }

    private var anyUnread: Bool {
        viewModel.messages.contains { ids.contains($0.id) && !$0.isRead }
    }

    private var singleDraft: StoredMessage? {
        guard orderedIDs.count == 1 else { return nil }
        return viewModel.messages.first { $0.id == orderedIDs[0] && $0.folder == .drafts }
    }

    private var replyID: Int64? {
        viewModel.focusedMessageID(in: ids)
    }

    private func compose(_ request: ComposeRequest, id: Int64) {
        Task {
            await viewModel.selectMessage(id)
            viewModel.openCompose(request)
        }
    }
}

/// Pale rounded selection, a little deeper than a flat gray wash. The system highlight is vivid blue.
private struct MessageSelectionBackground: View {
    var isSelected: Bool

    var body: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Self.fill)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
        }
    }

    private static let fill = Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if dark {
            return NSColor(srgbRed: 0.20, green: 0.26, blue: 0.36, alpha: 1)
        }
        return NSColor(srgbRed: 222 / 255, green: 232 / 255, blue: 252 / 255, alpha: 1)
    }))
}

/// Inserted mail rows stay at the table's default height until AppKit is asked to measure them again.
private struct TableRowHeightRefresher: NSViewRepresentable {
    var signature: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context _: Context) -> NSView {
        TableAssistView(frame: .zero)
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.signature != signature else { return }
        context.coordinator.signature = signature
        DispatchQueue.main.async {
            Self.invalidateRowHeights(from: view)
        }
    }

    final class Coordinator {
        var signature: Int?
    }

    private static func invalidateRowHeights(from view: NSView, attempt: Int = 0) {
        guard let table = enclosingTable(from: view) else {
            guard attempt < 5 else { return }
            DispatchQueue.main.async {
                invalidateRowHeights(from: view, attempt: attempt + 1)
            }
            return
        }
        let count = table.numberOfRows
        guard count > 0 else { return }
        table.usesAutomaticRowHeights = true
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< count))
        hideSystemSelection(of: table)
    }

    fileprivate static func hideSystemSelection(of table: NSTableView) {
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

    /// SwiftUI repaints the accent selection after each update, so the plain style is put back during layout.
    final class TableAssistView: NSView {
        override func layout() {
            super.layout()
            guard let table = TableRowHeightRefresher.enclosingTable(from: self) else { return }
            TableRowHeightRefresher.hideSystemSelection(of: table)
        }
    }
}
