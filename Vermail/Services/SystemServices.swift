import AppKit
import Foundation
import UserNotifications

@MainActor
protocol DockBadgeUpdating: AnyObject {
    func updateBadge(to label: String?)
}

@MainActor
protocol MailAnnouncing: AnyObject {
    func authorizationGranted() async -> Bool
    func post(_ alerts: [MailAlert], sound: NewMailSoundChoice?) async
}

@MainActor
protocol NewMailSoundPlaying: AnyObject {
    func play()
}

struct MenuBarSnapshot: Equatable, Sendable {
    var isVisible: Bool
    var unreadCount: Int
    var canCheck: Bool
}

@MainActor
protocol MenuBarControlling: AnyObject {
    func render(_ snapshot: MenuBarSnapshot, onCheck: @escaping () -> Void)
}

@MainActor
struct SystemServices {
    var dockBadge: any DockBadgeUpdating
    var announcer: any MailAnnouncing
    var sound: any NewMailSoundPlaying
    var menuBar: any MenuBarControlling
    var applicationIsActive: () -> Bool

    static func live(preferences: AppPreferencesStore) -> SystemServices {
        SystemServices(
            dockBadge: DockTileBadge(),
            announcer: SystemMailAnnouncer(),
            sound: PreferenceNewMailSound(preferences: preferences),
            menuBar: StatusItemMenuBar(),
            applicationIsActive: { NSApp.isActive }
        )
    }

    static var quiet: SystemServices {
        SystemServices(
            dockBadge: IgnoredDockBadge(),
            announcer: SilentAnnouncer(),
            sound: SilentNewMailSound(),
            menuBar: HiddenMenuBar(),
            applicationIsActive: { false }
        )
    }
}

@MainActor
final class IgnoredDockBadge: DockBadgeUpdating {
    private(set) var label: String?

    func updateBadge(to label: String?) {
        self.label = label
    }
}

enum DockBadgeAuthorization {
    static func needsRequest(status: UNAuthorizationStatus, badge: UNNotificationSetting) -> Bool {
        switch status {
        case .denied:
            false
        case .authorized, .provisional, .ephemeral:
            badge != .enabled
        case .notDetermined:
            true
        @unknown default:
            true
        }
    }
}

@MainActor
final class DockTileBadge: DockBadgeUpdating {
    func updateBadge(to label: String?) {
        apply(label)
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard DockBadgeAuthorization.needsRequest(
                status: settings.authorizationStatus,
                badge: settings.badgeSetting
            ) else { return }
            let options: UNAuthorizationOptions = [.alert, .sound, .badge]
            UNUserNotificationCenter.current().requestAuthorization(options: options) { _, _ in
                Task { @MainActor in
                    self.apply(label)
                }
            }
        }
    }

    private func apply(_ label: String?) {
        let tile = NSApp.dockTile
        tile.contentView = nil
        tile.badgeLabel = label
        tile.display()
        let count = Self.badgeCount(from: label)
        UNUserNotificationCenter.current().setBadgeCount(count) { _ in
            Task { @MainActor in
                let tile = NSApp.dockTile
                tile.contentView = nil
                tile.badgeLabel = label
                tile.display()
            }
        }
    }

    private static func badgeCount(from label: String?) -> Int {
        guard let label, let number = Int(label.filter(\.isNumber)) else { return 0 }
        return number
    }
}

@MainActor
final class HiddenMenuBar: MenuBarControlling {
    func render(_: MenuBarSnapshot, onCheck _: @escaping () -> Void) {}
}

@MainActor
final class SilentAnnouncer: MailAnnouncing {
    func authorizationGranted() async -> Bool {
        false
    }

    func post(_: [MailAlert], sound _: NewMailSoundChoice?) async {}
}

@MainActor
final class SystemMailAnnouncer: MailAnnouncing {
    func authorizationGranted() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            let options: UNAuthorizationOptions = [.alert, .sound, .badge]
            return await (try? center.requestAuthorization(options: options)) ?? false
        default:
            return false
        }
    }

    func post(_ alerts: [MailAlert], sound: NewMailSoundChoice?) async {
        let center = UNUserNotificationCenter.current()
        let fileName = sound.flatMap { NewMailSoundPlayer.notificationFileName(for: $0) }
        for (index, alert) in alerts.enumerated() {
            try? await center.add(request(for: alert, soundFileName: index == 0 ? fileName : nil))
        }
    }

    private func request(for alert: MailAlert, soundFileName: String?) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.subtitle = alert.subtitle ?? ""
        content.body = alert.body
        if let soundFileName {
            content.sound = UNNotificationSound(named: UNNotificationSoundName(rawValue: soundFileName))
        }
        return UNNotificationRequest(identifier: alert.identifier, content: content, trigger: nil)
    }
}

@MainActor
final class SilentNewMailSound: NewMailSoundPlaying {
    func play() {}
}

@MainActor
final class SleepWakeMonitor: NSObject {
    private let onWake: @MainActor () -> Void

    init(onWake: @escaping @MainActor () -> Void) {
        self.onWake = onWake
        super.init()
    }

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleWake() {
        onWake()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
