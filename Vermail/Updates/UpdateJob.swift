import Darwin
import Foundation

struct UpdateJob: Codable, Equatable, Sendable {
    var zipPath: String
    var destinationPath: String
    var parentPID: Int32
    /// Marketing version the archive must contain. Older jobs omit it.
    var expectedVersion: String?

    init(zipPath: String, destinationPath: String, parentPID: Int32, expectedVersion: String? = nil) {
        self.zipPath = zipPath
        self.destinationPath = destinationPath
        self.parentPID = parentPID
        self.expectedVersion = expectedVersion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        zipPath = try container.decode(String.self, forKey: .zipPath)
        destinationPath = try container.decode(String.self, forKey: .destinationPath)
        parentPID = try container.decode(Int32.self, forKey: .parentPID)
        expectedVersion = try container.decodeIfPresent(String.self, forKey: .expectedVersion)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(zipPath, forKey: .zipPath)
        try container.encode(destinationPath, forKey: .destinationPath)
        try container.encode(parentPID, forKey: .parentPID)
        try container.encodeIfPresent(expectedVersion, forKey: .expectedVersion)
    }

    private enum CodingKeys: String, CodingKey {
        case zipPath
        case destinationPath
        case parentPID
        case expectedVersion
    }
}

enum UpdateJobLocation {
    /// Sandboxed Vermail cannot pass launch arguments to another app on this macOS.
    /// Both processes use this container path instead.
    static var file: URL {
        file(home: realHomeDirectory())
    }

    /// `homeDirectoryForCurrentUser` is the container while Vermail is sandboxed, and the real
    /// home while the updater is not. The passwd entry is the same for both.
    static func realHomeDirectory() -> URL {
        guard let directory = getpwuid(getuid())?.pointee.pw_dir else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
    }

    static func file(home: URL) -> URL {
        home
            .appending(path: "Library/Containers/com.etherlord.vermail/Data/Library")
            .appending(path: "Application Support/Vermail/Updates/update-job.json")
    }
}

struct AppRelease: Equatable, Sendable {
    var version: String
    var notes: String
    var assetURL: URL
    var checksumURL: URL
    var signatureURL: URL
}

struct UpdatePrompt: Equatable, Sendable {
    var now: Date
    var current: String
    var release: AppRelease
    var manual: Bool
}
