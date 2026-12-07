import AppKit
import SwiftUI

@MainActor
enum WindowFrameStore {
    /// Restores a previously saved frame, then keeps saving this window's frame.
    @discardableResult
    static func restore(_ window: NSWindow, name: String) -> Bool {
        let restored = window.setFrameUsingName(name)
        window.setFrameAutosaveName(name)
        return restored
    }
}

/// Remembers a SwiftUI window's size and position. The restore waits until SwiftUI
/// has applied its default size, otherwise that default overwrites the saved frame.
struct WindowFrameAutosave: NSViewRepresentable {
    var name: String
    var iconOnlyToolbar = false

    func makeNSView(context _: Context) -> NSView {
        let view = FrameAutosaveView()
        view.autosaveName = name
        view.iconOnlyToolbar = iconOnlyToolbar
        return view
    }

    func updateNSView(_ view: NSView, context _: Context) {
        guard let view = view as? FrameAutosaveView else { return }
        view.autosaveName = name
        view.iconOnlyToolbar = iconOnlyToolbar
        view.scheduleRestore()
    }
}

private final class FrameAutosaveView: NSView {
    var autosaveName = ""
    var iconOnlyToolbar = false
    private var scheduled = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated {
            scheduled = false
            pinTitlebarSeparators()
            scheduleRestore()
        }
    }

    override func layout() {
        super.layout()
        MainActor.assumeIsolated {
            pinTitlebarSeparators()
        }
    }

    /// Column separators otherwise appear only while the pointer is over that panel.
    @MainActor
    private func pinTitlebarSeparators() {
        guard let window else { return }
        if window.titlebarSeparatorStyle != .line {
            window.titlebarSeparatorStyle = .line
        }
        guard let content = window.contentView else { return }
        pinTitlebarSeparators(in: content)
    }

    @MainActor
    private func pinTitlebarSeparators(in view: NSView) {
        var responder: NSResponder? = view.nextResponder
        while let current = responder, !(current is NSWindow) {
            if let controller = current as? NSSplitViewController {
                for item in controller.splitViewItems where item.titlebarSeparatorStyle != .line {
                    item.titlebarSeparatorStyle = .line
                }
                break
            }
            responder = current.nextResponder
        }
        for subview in view.subviews {
            pinTitlebarSeparators(in: subview)
        }
    }

    @MainActor
    func scheduleRestore() {
        guard window != nil, !scheduled, !autosaveName.isEmpty else { return }
        scheduled = true
        let name = autosaveName
        let iconOnly = iconOnlyToolbar
        // SwiftUI applies `.defaultSize` during the next layout. Restore after that, then start saving.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.applySavedFrame(name)
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let window = self?.window else { return }
                        WindowFrameStore.restore(window, name: name)
                        if iconOnly {
                            window.toolbar?.displayMode = .iconOnly
                        }
                    }
                }
            }
        }
    }

    @MainActor
    private func applySavedFrame(_ name: String) {
        guard let window else { return }
        _ = window.setFrameUsingName(name)
    }
}
