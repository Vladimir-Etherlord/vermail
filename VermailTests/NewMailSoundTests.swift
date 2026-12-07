import Foundation
import MailCore
import Testing
@testable import Vermail

struct NewMailSoundTests {
    @Test func catalogListsAudioNamesOnceAndSkipsOtherFiles() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a".utf8).write(to: root.appending(path: "Glass.aiff"))
        try Data("b".utf8).write(to: root.appending(path: "Ping.aiff"))
        try Data("c".utf8).write(to: root.appending(path: "notes.txt"))
        let duplicate = root.appending(path: "more", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: duplicate, withIntermediateDirectories: true)
        try Data("d".utf8).write(to: duplicate.appending(path: "Glass.caf"))

        let names = NewMailSoundCatalog.names(in: [root, duplicate])
        #expect(names == ["Glass", "Ping"])
        #expect(NewMailSoundCatalog.url(named: "Ping", in: [root])?.lastPathComponent == "Ping.aiff")
    }

    @Test func installReplacesThePreviousNotificationCopy() throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "in", directoryHint: .isDirectory)
        let sounds = root.appending(path: "Sounds", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let aiff = source.appending(path: "Glass.aiff")
        try Data("glass".utf8).write(to: aiff)

        let first = try NewMailSoundFile.install(from: aiff, into: sounds)
        #expect(first == "VermailNewMail.aiff")
        #expect(try Data(contentsOf: sounds.appending(path: first)) == Data("glass".utf8))

        let mp3 = source.appending(path: "Custom.mp3")
        try Data("custom".utf8).write(to: mp3)
        let second = try NewMailSoundFile.install(from: mp3, into: sounds)
        #expect(second == "VermailNewMail.mp3")
        #expect(!FileManager.default.fileExists(atPath: sounds.appending(path: first).fileSystemPath))
        #expect(try Data(contentsOf: sounds.appending(path: second)) == Data("custom".utf8))
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "NewMailSound-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
