// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The installation key: an Ed25519 key that signs the grant poll, refreshes and the channel upgrade.
/// Core binds each signature to the method, path, time, a one-use nonce and the sha256 of the request's credential.
public struct InstallationKey {
    let key: Curve25519.Signing.PrivateKey
    public init() { key = .init() }
    public init(raw: Data) throws { key = try .init(rawRepresentation: raw) }
    public var raw: Data { key.rawRepresentation }
    /// The public key as Core reads it: base64url of the raw 32 bytes, 43 characters.
    public var publicKey: String { key.publicKey.rawRepresentation.base64URL }

    public func headers(method: String, path: String, bind: String, now: Date = Date(),
                        nonce: String = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64URL) throws -> [String: String] {
        let timestamp = String(Int(now.timeIntervalSince1970))
        let message = ["adastrion-code-sig-v1", method.uppercased(), path, timestamp, nonce, sha256Hex(Data(bind.utf8))].joined(separator: "\n")
        let signature = try key.signature(for: Data(message.utf8))
        return ["x-adastrion-timestamp": timestamp, "x-adastrion-nonce": nonce, "x-adastrion-signature": signature.base64URL]
    }

    func verify(_ signature: Data, message: Data) -> Bool { key.publicKey.isValidSignature(signature, for: message) }
}

public func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

public extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
