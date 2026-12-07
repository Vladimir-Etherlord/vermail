import AppKit
import CryptoKit
import Darwin
import Foundation

enum AppUpdateError: Error, LocalizedError {
    case feedFailed
    case downloadFailed
    case helperMissing
    case helperLaunchFailed
    case translocated
    case notWritable
    case staleDownload
    case invalidSignature
    case checksumMismatch

    var errorDescription: String? {
        switch self {
        case .feedFailed:
            String(localized: "Couldn't check for updates.")
        case .downloadFailed:
            String(localized: "The update could not be downloaded.")
        case .helperMissing:
            String(localized: "This copy of Vermail does not include the updater.")
        case .helperLaunchFailed:
            String(localized: "The update installer could not be opened.")
        case .translocated:
            String(localized: "Move Vermail into the Applications folder, then update it.")
        case .notWritable:
            String(localized: "Vermail cannot replace itself in this folder.")
        case .staleDownload:
            String(localized: "The downloaded update is not a newer version of Vermail.")
        case .invalidSignature:
            String(localized: "The update signature is invalid.")
        case .checksumMismatch:
            String(localized: "The downloaded update was damaged or modified.")
        }
    }
}

enum UpdateLauncher {
    static func install(_ release: AppRelease, onDownloadProgress: @escaping @Sendable (Double?) -> Void) async throws {
        try validateLocation()
        let directory = try updatesDirectory()
        let expectedDigest = try await authenticatedDigest(for: release)
        let zip = try await download(
            release,
            expectedDigest: expectedDigest,
            into: directory,
            onProgress: onDownloadProgress
        )
        try requireExpectedVersion(zip, release.version)
        let jobURL = try writeJob(zip: zip, expectedVersion: release.version)
        try await openHelper(jobURL: jobURL)
    }

    private static func authenticatedDigest(for release: AppRelease) async throws -> String {
        async let checksumFile = downloadData(release.checksumURL)
        async let signature = downloadData(release.signatureURL)
        let (checksum, signedChecksum) = try await (checksumFile, signature)
        return try ReleaseAuthenticator().expectedDigest(
            checksumFile: checksum,
            signature: signedChecksum
        )
    }

    private static func validateLocation() throws {
        let bundle = Bundle.main.bundleURL.path(percentEncoded: false)
        if bundle.contains("AppTranslocation") {
            throw AppUpdateError.translocated
        }
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().path(percentEncoded: false)
        // Sandbox hides writes outside the container. The updater is outside it and uses the user's rights.
        guard UpdateLocation.userCanWrite(parent) else {
            throw AppUpdateError.notWritable
        }
    }

    private static func updatesDirectory() throws -> URL {
        let folder = UpdateJobLocation.file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func download(
        _ release: AppRelease,
        expectedDigest: String,
        into directory: URL,
        onProgress: @escaping @Sendable (Double?) -> Void
    ) async throws -> URL {
        let (bytes, response) = try await openDownload(release.assetURL)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw AppUpdateError.downloadFailed
        }
        onProgress(nil)
        let destination = prepareArchive(in: directory, version: release.version)
        let fileManager = FileManager.default
        fileManager.createFile(atPath: destination.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer {
            try? handle.close()
        }

        let expected = response.expectedContentLength
        var received: Int64 = 0
        var buffer: [UInt8] = []
        var hasher = SHA256()
        buffer.reserveCapacity(64 * 1024)

        for try await byte in bytes {
            buffer.append(byte)
            received += 1
            if buffer.count >= 64 * 1024 {
                let chunk = Data(buffer)
                hasher.update(data: chunk)
                try handle.write(contentsOf: chunk)
                buffer.removeAll(keepingCapacity: true)
            }
            if expected > 0, received.isMultiple(of: 16 * 1024) {
                let ratio = min(max(Double(received) / Double(expected), 0), 1)
                onProgress(ratio)
            }
        }

        if !buffer.isEmpty {
            let chunk = Data(buffer)
            hasher.update(data: chunk)
            try handle.write(contentsOf: chunk)
        }
        guard ReleaseAuthenticator.digestHex(hasher.finalize()) == expectedDigest else {
            throw AppUpdateError.checksumMismatch
        }
        if expected > 0 {
            onProgress(1)
        }
        return destination
    }

    private static func openDownload(_ url: URL) async throws -> (URLSession.AsyncBytes, URLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 600)
        request.setValue("Vermail", forHTTPHeaderField: "User-Agent")
        return try await URLSession.shared.bytes(for: request)
    }

    private static func downloadData(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Vermail", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200 ..< 300).contains(http.statusCode),
              data.count <= 4 * 1024
        else {
            throw AppUpdateError.invalidSignature
        }
        return data
    }

    /// A fixed name reused the previous archive. The last install put 0.9.7 back over a newer copy.
    private static func prepareArchive(in directory: URL, version: String) -> URL {
        let fileManager = FileManager.default
        let existing = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in existing where file.pathExtension.lowercased() == "zip" {
            try? fileManager.removeItem(at: file)
        }
        let safe = version.filter { $0.isNumber || $0 == "." }
        let name = safe.isEmpty ? "Vermail-macos.zip" : "Vermail-\(safe).zip"
        return directory.appending(path: name)
    }

    private static func requireExpectedVersion(_ zip: URL, _ expected: String) throws {
        let found = try UpdateReplacer.marketingVersion(inZip: zip)
        guard let incoming = AppVersionNumber(found),
              let wanted = AppVersionNumber(expected),
              incoming == wanted,
              AppUpdatePolicy.isNewer(found, than: AppVersion.marketing)
        else {
            throw AppUpdateError.staleDownload
        }
    }

    private static func writeJob(zip: URL, expectedVersion: String) throws -> URL {
        let job = UpdateJob(
            zipPath: zip.path(percentEncoded: false),
            destinationPath: Bundle.main.bundleURL.standardizedFileURL.path(percentEncoded: false),
            parentPID: ProcessInfo.processInfo.processIdentifier,
            expectedVersion: expectedVersion
        )
        try JSONEncoder().encode(job).write(to: UpdateJobLocation.file, options: .atomic)
        return UpdateJobLocation.file
    }

    private static func openHelper(jobURL _: URL) async throws {
        let helper = Bundle.main.bundleURL
            .appending(path: "Contents/Helpers/VermailUpdater.app", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: helper.path(percentEncoded: false)) else {
            throw AppUpdateError.helperMissing
        }
        // A sandboxed app cannot pass command-line arguments through Launch Services.
        // The helper reads UpdateJobLocation.file.
        let configuration = UpdateReplacer.foregroundLaunch()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.openApplication(at: helper, configuration: configuration) { application, error in
                if error != nil || application == nil {
                    continuation.resume(throwing: AppUpdateError.helperLaunchFailed)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

enum UpdateLocation {
    /// POSIX write access of the current user. Owner rights win, then a matching group, then others.
    static func userCanWrite(_ path: String) -> Bool {
        var info = stat()
        guard path.withCString({ stat($0, &info) }) == 0 else { return false }
        let mode = info.st_mode
        if info.st_uid == getuid() {
            return (mode & S_IWUSR) != 0
        }
        if (mode & S_IWGRP) != 0, belongsToGroup(info.st_gid) {
            return true
        }
        return (mode & S_IWOTH) != 0
    }

    private static func belongsToGroup(_ group: gid_t) -> Bool {
        if group == getgid() || group == getegid() {
            return true
        }
        var groups = [gid_t](repeating: 0, count: Int(NGROUPS_MAX))
        let count = getgroups(Int32(groups.count), &groups)
        guard count > 0 else { return false }
        return groups.prefix(Int(count)).contains(group)
    }
}
