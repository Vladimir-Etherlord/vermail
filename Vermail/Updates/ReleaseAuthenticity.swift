import CryptoKit
import Foundation

struct ReleaseAuthenticator: Sendable {
    static let embeddedPublicKey =
        Data(base64Encoded: "BVqiJshqpE2QkaNhdbyPin2jkcTT3RhxYgZ3dOnNBjE=") ?? Data()

    private let publicKey: Curve25519.Signing.PublicKey

    init(publicKey: Data = Self.embeddedPublicKey) throws {
        self.publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
    }

    func expectedDigest(checksumFile: Data, signature: Data) throws -> String {
        guard publicKey.isValidSignature(signature, for: checksumFile) else {
            throw AppUpdateError.invalidSignature
        }
        let text = String(decoding: checksumFile, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = text.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else {
            throw AppUpdateError.invalidSignature
        }
        return digest.lowercased()
    }

    static func digestHex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
