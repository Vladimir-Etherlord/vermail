import AppKit
import Testing
@testable import Vermail

struct SidebarSelectionColorTests {
    @Test func lightPanelGetsADarkerBarAndDarkPanelGetsALighterOne() {
        let light = NSColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1)
        let dark = NSColor(srgbRed: 0.16, green: 0.17, blue: 0.20, alpha: 1)
        let lightBar = SidebarSelectionColor.fill(against: light)
        let darkBar = SidebarSelectionColor.fill(against: dark)
        #expect(brightness(lightBar) < brightness(light) - 0.05)
        #expect(brightness(darkBar) > brightness(dark) + 0.05)
    }

    private func brightness(_ color: NSColor) -> CGFloat {
        let resolved = color.usingColorSpace(.sRGB) ?? color
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (0.2126 * red) + (0.7152 * green) + (0.0722 * blue)
    }
}

@MainActor
struct WindowFrameStoreTests {
    @Test func savedFrameIsRestoredForTheNextWindow() {
        let name = "VermailTest-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(name)") }

        let first = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        first.setFrame(NSRect(x: 120, y: 140, width: 880, height: 640), display: false)
        first.saveFrame(usingName: name)

        let second = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        #expect(WindowFrameStore.restore(second, name: name))
        #expect(second.frame.width == 880)
        #expect(second.frame.height == 640)
    }
}
