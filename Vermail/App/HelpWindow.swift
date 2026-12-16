import AppKit
import SwiftUI

@MainActor
final class HelpWindowPresenter {
    static let shared = HelpWindowPresenter()

    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Vermail Help")
        window.minSize = NSSize(width: 360, height: 280)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingController(rootView: HelpView())
        hosting.sizingOptions = []
        window.contentViewController = hosting
        if !WindowFrameStore.restore(window, name: "VermailHelp") {
            window.center()
        }
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

private struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Vermail keeps mail from every account in shared folders.")
                Text("Each account uses its own POP3 or IMAP server.")
                Text("Choose a folder on the left. The list is in the middle, and the open message is on the right.")
                Text("Search above the list filters the current folder.")
                Text("Write, reply, and forward from the Message menu.")
                Text("Drop files onto the compose window to attach them.")
                Text("Accounts, language, and update checks are in Settings.")
                Text("Keyboard Shortcuts")
                    .font(.headline)
                    .padding(.top, 4)
                shortcuts
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowResizeEnabler(minSize: CGSize(width: 360, height: 280)))
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 6) {
            shortcut("New Message", keys: "⌘N")
            shortcut("Reply", keys: "⌘R")
            shortcut("Reply All", keys: "⇧⌘R")
            shortcut("Forward", keys: "⇧⌘F")
            shortcut("Archive", keys: "⇧⌘A")
            shortcut("Delete", keys: "⌘⌫")
        }
    }

    private func shortcut(_ title: LocalizedStringKey, keys: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 16)
            Text(verbatim: keys)
                .foregroundStyle(.secondary)
                .monospaced()
        }
    }
}
