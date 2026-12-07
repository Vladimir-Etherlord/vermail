import AppKit
import CryptoKit
import Foundation
import Testing
@testable import Vermail

struct AppUpdateTests {
    @Test func versionsCompareNumericallyAndIgnoreALeadingV() throws {
        let current = try #require(AppVersionNumber("0.9.0"))
        let patch = try #require(AppVersionNumber("v0.9.1"))
        let minor = try #require(AppVersionNumber("0.10.0"))
        #expect(current < patch)
        #expect(patch < minor)
        #expect(patch == AppVersionNumber("0.9.1"))
        #expect(AppVersionNumber("0.9") == AppVersionNumber("0.9.0"))
        #expect(AppVersionNumber("later") == nil)
    }

    @Test func checksFollowTheIntervalAndTheSkipAndRemindChoices() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var preferences = AppPreferences()
        #expect(AppUpdatePolicy.shouldCheck(preferences, now: now))
        preferences.lastUpdateCheckAt = now
        #expect(!AppUpdatePolicy.shouldCheck(preferences, now: now.addingTimeInterval(3600)))
        let due = now.addingTimeInterval(AppUpdatePolicy.day)
        #expect(AppUpdatePolicy.shouldCheck(preferences, now: due))

        let release = try sampleRelease("0.9.1")
        var prompt = UpdatePrompt(now: due, current: "0.9.0", release: release, manual: false)
        #expect(AppUpdatePolicy.shouldPrompt(preferences, prompt))
        preferences.skippedUpdateVersion = "0.9.1"
        #expect(!AppUpdatePolicy.shouldPrompt(preferences, prompt))
        prompt.manual = true
        #expect(AppUpdatePolicy.shouldPrompt(preferences, prompt))

        preferences.skippedUpdateVersion = nil
        preferences.pendingUpdateVersion = "0.9.1"
        preferences.updateRemindAfter = due.addingTimeInterval(AppUpdatePolicy.day)
        prompt.manual = false
        #expect(!AppUpdatePolicy.shouldPrompt(preferences, prompt))
        prompt.now = preferences.updateRemindAfter ?? due
        #expect(AppUpdatePolicy.shouldPrompt(preferences, prompt))
        preferences.checkForUpdates = false
        #expect(!AppUpdatePolicy.shouldCheck(preferences, now: due))
    }

    @Test func releaseParserRequiresTheSignedVermailArchive() throws {
        let parsed = try GitHubReleaseParser.release(from: Data(releaseJSON.utf8))
        let release = try #require(parsed)
        #expect(release.version == "0.10.0")
        #expect(release.notes == "Fixes")
        #expect(release.assetURL.absoluteString == "https://example.com/Vermail-macos.zip")
        #expect(release.checksumURL.absoluteString == "https://example.com/Vermail-macos.zip.sha256")
        #expect(release.signatureURL.absoluteString == "https://example.com/Vermail-macos.zip.sha256.sig")
        let notes = #"{"tag_name":"build","body":"","assets":[]}"#
        #expect(try GitHubReleaseParser.release(from: Data(notes.utf8)) == nil)
        let unsigned = """
        {"tag_name":"v0.10.0","body":"","assets":[
        {"name":"Vermail-macos.zip","browser_download_url":"https://example.com/Vermail-macos.zip"}]}
        """
        #expect(try GitHubReleaseParser.release(from: Data(unsigned.utf8)) == nil)
    }

    @Test func releaseManifestRequiresAValidSignature() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let checksum = Data((String(repeating: "a", count: 64) + "  Vermail-macos.zip\n").utf8)
        let signature = try privateKey.signature(for: checksum)
        let authenticator = try ReleaseAuthenticator(publicKey: privateKey.publicKey.rawRepresentation)
        #expect(try authenticator.expectedDigest(checksumFile: checksum, signature: signature) == String(
            repeating: "a",
            count: 64
        ))
        var damaged = checksum
        damaged[0] = 0x62
        #expect(throws: AppUpdateError.self) {
            try authenticator.expectedDigest(checksumFile: damaged, signature: signature)
        }
    }

    @Test func oldPreferencesKeepUpdateChecksEnabled() throws {
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: Data("{}".utf8))
        #expect(decoded.checkForUpdates)
        #expect(decoded.updateCheckIntervalDays == 1)
        #expect(decoded.pendingUpdateVersion == nil)
    }

    @Test func userWriteFollowsOwnershipRatherThanTheSandbox() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "VermailWrite-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let open = root.appending(path: "open", directoryHint: .isDirectory)
        let locked = root.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: open.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        #expect(UpdateLocation.userCanWrite(open.path(percentEncoded: false)))
        #expect(!UpdateLocation.userCanWrite(locked.path(percentEncoded: false)))
        #expect(UpdateLocation.userCanWrite("/Applications"))
    }

    @Test func helperInsideTheAppMustMoveOutBeforeReplacingIt() {
        let embedded = URL(fileURLWithPath: "/Applications/Vermail.app/Contents/Helpers/VermailUpdater.app")
        let external = URL(fileURLWithPath: "/private/tmp/VermailUpdater.app")
        #expect(UpdateReplacer.bundleIsInsideHostApplication(embedded))
        #expect(!UpdateReplacer.bundleIsInsideHostApplication(external))
        let launch = UpdateReplacer.foregroundLaunch()
        #expect(launch.activates)
        #expect(launch.createsNewApplicationInstance)
        #expect(!launch.hides)
    }

    @Test func relaunchAfterAnUpdateDoesNotPromptAgain() {
        let launched = ["/Applications/Vermail.app/Contents/MacOS/Vermail", "--foreground"]
        #expect(UpdateLaunch.suppressesAutomaticPrompt(launched))
        #expect(!UpdateLaunch.suppressesAutomaticPrompt(["/Applications/Vermail.app/Contents/MacOS/Vermail"]))
    }

    @Test func updateWindowFrameIsCenteredOnTheVisibleScreen() {
        let visible = NSRect(x: 100, y: 40, width: 1440, height: 800)
        let frame = UpdateReplacer.centeredFrame(size: NSSize(width: 460, height: 280), visible: visible)
        #expect(frame.midX == visible.midX)
        #expect(frame.midY == visible.midY)
        #expect(frame.size == NSSize(width: 460, height: 280))
    }

    @Test func updateJobPathUsesTheRealHomeRatherThanTheSandboxHome() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let file = UpdateJobLocation.file(home: home).path(percentEncoded: false)
        let expected = "/Users/example/Library/Containers/com.etherlord.vermail/Data/Library/"
            + "Application Support/Vermail/Updates/update-job.json"
        #expect(file == expected)
        #expect(!file.contains("/Data/Library/Containers/com.etherlord.vermail/Data/Library/Containers/"))
    }

    @Test func oldUpdateJobDecodesWithoutAnExpectedVersion() throws {
        let json = #"{"zipPath":"/tmp/a.zip","destinationPath":"/Applications/Vermail.app","parentPID":12}"#
        let job = try JSONDecoder().decode(UpdateJob.self, from: Data(json.utf8))
        #expect(job.parentPID == 12)
        #expect(job.expectedVersion == nil)
    }

    @Test func installerRejectsAnArchiveThatIsNotNewer() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "VermailGate-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = try fakeApp(at: root.appending(path: "installed"), version: "0.9.7")
        let same = try fakeApp(at: root.appending(path: "same"), version: "0.9.7")
        #expect(throws: UpdateReplaceError.self) {
            try UpdateReplacer.validateInstall(application: same, expectedVersion: "0.9.12", replacing: installed)
        }
        let newer = try fakeApp(at: root.appending(path: "newer"), version: "0.9.12")
        try UpdateReplacer.validateInstall(application: newer, expectedVersion: "0.9.12", replacing: installed)
        let zip = try zipApp(newer, at: root.appending(path: "Vermail-0.9.12.zip"))
        #expect(try UpdateReplacer.marketingVersion(inZip: zip) == "0.9.12")
    }

    @Test func archiveContainsTheApplicationBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "VermailUpdate-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let packed = try makeArchive(at: root, marker: "new")
        let unpacked = root.appending(path: "unpacked", directoryHint: .isDirectory)
        try UpdateReplacer.unzip(packed, into: unpacked)
        let application = try #require(UpdateReplacer.application(in: unpacked))
        let marker = application.appending(path: "Contents/Marker.txt")
        #expect(try String(contentsOf: marker, encoding: .utf8) == "new")
    }

    private func fakeApp(at directory: URL, version: String) throws -> URL {
        let contents = directory.appending(path: "Vermail.app/Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>\(version)</string></dict></plist>
        """
        try Data(plist.utf8).write(to: contents.appending(path: "Info.plist"))
        return directory.appending(path: "Vermail.app", directoryHint: .isDirectory)
    }

    private func zipApp(_ application: URL, at zip: URL) throws -> URL {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", application.path(percentEncoded: false), zip.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return zip
    }

    private func sampleRelease(_ version: String) throws -> AppRelease {
        let url = try #require(URL(string: "https://example.com/\(version).zip"))
        let checksum = try #require(URL(string: "https://example.com/\(version).zip.sha256"))
        let signature = try #require(URL(string: "https://example.com/\(version).zip.sha256.sig"))
        return AppRelease(
            version: version,
            notes: "",
            assetURL: url,
            checksumURL: checksum,
            signatureURL: signature
        )
    }

    private func makeArchive(at root: URL, marker: String) throws -> URL {
        let contents = root.appending(path: "src/Vermail.app/Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: contents.appending(path: "Marker.txt"))
        let zip = root.appending(path: "Vermail-macos.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [
            "-c", "-k", "--keepParent",
            root.appending(path: "src/Vermail.app").path(percentEncoded: false),
            zip.path(percentEncoded: false),
        ]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return zip
    }

    private let releaseJSON = """
    {"tag_name":"v0.10.0","body":"Fixes\\n","assets":[
    {"name":"notes.txt","browser_download_url":"https://example.com/notes.txt"},
    {"name":"other.zip","browser_download_url":"https://example.com/other.zip"},
    {"name":"Vermail-macos.zip","browser_download_url":"https://example.com/Vermail-macos.zip"},
    {"name":"Vermail-macos.zip.sha256","browser_download_url":"https://example.com/Vermail-macos.zip.sha256"},
    {"name":"Vermail-macos.zip.sha256.sig","browser_download_url":"https://example.com/Vermail-macos.zip.sha256.sig"}]}
    """
}
