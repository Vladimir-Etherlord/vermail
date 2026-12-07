import AppKit
import Foundation
import MailCore

struct NewMailSoundChoice: Equatable, Sendable {
    var systemName: String
    var bookmark: Data?

    init(_ preferences: AppPreferences) {
        systemName = preferences.newMailSoundName
        bookmark = preferences.newMailSoundBookmark
    }

    var usesFile: Bool {
        bookmark != nil
    }
}

enum NewMailSoundCatalog {
    static let defaultName = "Glass"
    static let audioExtensions: Set<String> = ["aiff", "aif", "caf", "wav", "mp3", "m4a", "m4r", "aac"]

    static var systemDirectories: [URL] {
        [
            URL(fileURLWithPath: "/System/Library/Sounds", isDirectory: true),
            URL(fileURLWithPath: "/Library/Sounds", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser
                .appending(path: "Library/Sounds", directoryHint: .isDirectory),
        ]
    }

    static func names(in directories: [URL], fileManager: FileManager = .default) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for directory in directories {
            guard let items = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ) else { continue }
            for url in items where isAudio(url) {
                let name = url.deletingPathExtension().lastPathComponent
                guard seen.insert(name).inserted else { continue }
                names.append(name)
            }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func url(named name: String, in directories: [URL], fileManager: FileManager = .default) -> URL? {
        for directory in directories {
            guard let items = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            ) else { continue }
            if let match = items.first(where: { isAudio($0) && $0.deletingPathExtension().lastPathComponent == name }) {
                return match
            }
        }
        return nil
    }

    private static func isAudio(_ url: URL) -> Bool {
        audioExtensions.contains(url.pathExtension.lowercased())
    }
}

enum NewMailSoundFile {
    static let notificationBaseName = "VermailNewMail"

    static func install(
        from source: URL,
        into soundsDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> String {
        try fileManager.createDirectory(at: soundsDirectory, withIntermediateDirectories: true)
        let existing = (try? fileManager.contentsOfDirectory(
            at: soundsDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        for file in existing where file.deletingPathExtension().lastPathComponent == notificationBaseName {
            try? fileManager.removeItem(at: file)
        }
        let ext = source.pathExtension.isEmpty ? "aiff" : source.pathExtension
        let filename = "\(notificationBaseName).\(ext)"
        let destination = soundsDirectory.appending(path: filename)
        if fileManager.fileExists(atPath: destination.fileSystemPath) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
        return filename
    }

    static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        return try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
    }
}

enum NewMailSoundPlayer {
    @MainActor private static var playing: NSSound?

    @MainActor
    static func play(_ preferences: AppPreferences) {
        playing?.stop()
        let sound = makeSound(preferences)
        playing = sound
        sound?.play()
    }

    @MainActor
    static func notificationFileName(for choice: NewMailSoundChoice) -> String? {
        guard let source = sourceURL(for: choice) else { return nil }
        let accessed = source.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                source.stopAccessingSecurityScopedResource()
            }
        }
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library", directoryHint: .isDirectory)
        let sounds = library.appending(path: "Sounds", directoryHint: .isDirectory)
        return try? NewMailSoundFile.install(from: source, into: sounds)
    }

    static func sourceURL(for choice: NewMailSoundChoice) -> URL? {
        if let bookmark = choice.bookmark, let url = NewMailSoundFile.resolve(bookmark) {
            return url
        }
        return NewMailSoundCatalog.url(named: choice.systemName, in: NewMailSoundCatalog.systemDirectories)
    }

    @MainActor
    private static func makeSound(_ preferences: AppPreferences) -> NSSound? {
        let choice = NewMailSoundChoice(preferences)
        guard let url = sourceURL(for: choice) else {
            return NSSound(named: NSSound.Name(choice.systemName))
        }
        if choice.usesFile {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            return NSSound(contentsOf: url, byReference: false)
        }
        return NSSound(named: NSSound.Name(choice.systemName))
            ?? NSSound(contentsOf: url, byReference: true)
    }
}

@MainActor
final class PreferenceNewMailSound: NewMailSoundPlaying {
    let preferences: AppPreferencesStore

    init(preferences: AppPreferencesStore) {
        self.preferences = preferences
    }

    func play() {
        NewMailSoundPlayer.play(preferences.preferences)
    }
}
