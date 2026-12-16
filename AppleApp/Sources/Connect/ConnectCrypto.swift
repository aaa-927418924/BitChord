import Foundation
import CryptoKit

/// BitChord Connect's cryptography, byte for byte the same as the desktop's
/// `desktop/src/connect/crypto.ts` and the Android app's `ConnectCrypto.kt`.
///
/// - Pairing is an ephemeral P-256 ECDH. The six-digit code comes from the
///   shared secret and both sides' hellos. The pairing key is derived from the
///   same secret and kept by both devices.
/// - Each connection derives two AES-256-GCM keys from the pairing key and
///   both hellos' nonces, one per direction. A frame is an 8-byte big-endian
///   counter followed by the sealed JSON (ciphertext + 16-byte tag); the
///   counter is the nonce's tail and only ever goes up.
enum ConnectCrypto {
    static let nonceBytes = 16
    private static let pairContext = "bitchord-connect/v1 pair"
    private static let keyInfo = "bitchord-connect/v1 key"
    private static let sessionInfo = "bitchord-connect/v1 session"

    static func nonce() -> Data {
        Data((0..<nonceBytes).map { _ in UInt8.random(in: 0...255) })
    }

    static func randomId() -> String {
        Data((0..<12).map { _ in UInt8.random(in: 0...255) })
            .map { String(format: "%02x", $0) }
            .joined()
    }

    // MARK: - P-256

    static func generateKeyPair() -> P256.KeyAgreement.PrivateKey {
        P256.KeyAgreement.PrivateKey()
    }

    /// X9.62 uncompressed: 0x04, then X and Y, 32 bytes each.
    static func encodePublic(_ key: P256.KeyAgreement.PrivateKey) -> Data {
        key.publicKey.x963Representation
    }

    static func decodePublic(_ raw: Data) throws -> P256.KeyAgreement.PublicKey {
        guard raw.count == 65, raw.first == 0x04 else {
            throw ConnectCryptoError.badPublicKey
        }
        return try P256.KeyAgreement.PublicKey(x963Representation: raw)
    }

    /// The shared X coordinate, 32 bytes — what Node's `ECDH.computeSecret` answers.
    static func agree(_ own: P256.KeyAgreement.PrivateKey, peerPub: Data) throws -> Data {
        let peer = try decodePublic(peerPub)
        let secret = try own.sharedSecretFromKeyAgreement(with: peer)
        return secret.withUnsafeBytes { Data($0) }
    }

    // MARK: - Pairing

    static func transcript(
        clientId: String,
        serverId: String,
        clientNonce: Data,
        serverNonce: Data,
        clientPub: Data,
        serverPub: Data
    ) -> Data {
        var data = Data()
        data.append(contentsOf: pairContext.utf8)
        data.append(0)
        data.append(contentsOf: clientId.utf8)
        data.append(0)
        data.append(contentsOf: serverId.utf8)
        data.append(0)
        data.append(clientNonce)
        data.append(serverNonce)
        data.append(clientPub)
        data.append(serverPub)
        return Data(SHA256.hash(data: data))
    }

    static func pairingCode(shared: Data, transcript: Data) -> String {
        let mac = hmac(key: shared, data: transcript)
        let bytes = [UInt8](mac.prefix(4))
        guard bytes.count == 4 else { return "000000" }
        let value = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        let n = value & 0x7fff_ffff
        return String(format: "%06d", Int(n % 1_000_000))
    }

    static func pairingKey(shared: Data, transcript: Data) -> Data {
        hkdf(ikm: shared, salt: transcript, info: keyInfo, length: 32)
    }

    // MARK: - Sessions

    /// The dialler's sending key and the listener's, in that order.
    static func sessionKeys(pairingKey: Data, clientNonce: Data, serverNonce: Data) -> (c2s: Data, s2c: Data) {
        let okm = hkdf(
            ikm: pairingKey,
            salt: clientNonce + serverNonce,
            info: sessionInfo,
            length: 64
        )
        return (Data(okm.prefix(32)), Data(okm.suffix(32)))
    }

    // MARK: - Primitives

    static func hmac(key: Data, data: Data) -> Data {
        let code = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
        return code.withUnsafeBytes { Data($0) }
    }

    /// RFC 5869, as Node's `hkdfSync('sha256', …)`.
    static func hkdf(ikm: Data, salt: Data, info: String, length: Int) -> Data {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: salt,
            info: Data(info.utf8),
            outputByteCount: length
        )
        return key.withUnsafeBytes { Data($0) }
    }
}

enum ConnectCryptoError: Error {
    case badPublicKey
    case sealFailed
    case badFrame
}

/// One direction of a session. Seals with an ever-rising counter and opens
/// only frames whose counter is above the last one seen.
final class ConnectChannel {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(sendKey: Data, receiveKey: Data) {
        self.sendKey = SymmetricKey(data: sendKey)
        self.receiveKey = SymmetricKey(data: receiveKey)
    }

    func seal(_ plain: Data) -> Data? {
        sent &+= 1
        let counter = sent
        guard let nonce = try? AES.GCM.Nonce(data: iv(counter: counter)) else { return nil }
        guard let box = try? AES.GCM.seal(plain, using: sendKey, nonce: nonce) else { return nil }
        var frame = Data()
        frame.append(counterBytes(counter))
        frame.append(box.ciphertext)
        frame.append(box.tag)
        return frame
    }

    func open(_ frame: Data) -> Data? {
        let bytes = [UInt8](frame)
        guard bytes.count >= 8 + 16 else { return nil }
        var counter: UInt64 = 0
        for i in 0..<8 { counter = (counter << 8) | UInt64(bytes[i]) }
        guard counter > received else { return nil }
        let tagStart = bytes.count - 16
        let ciphertext = Data(bytes[8..<tagStart])
        let tag = Data(bytes[tagStart..<bytes.count])
        guard let nonce = try? AES.GCM.Nonce(data: iv(counter: counter)),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag),
              let plain = try? AES.GCM.open(box, using: receiveKey)
        else { return nil }
        received = counter
        return plain
    }

    private func iv(counter: UInt64) -> Data {
        var data = Data([0, 0, 0, 0])
        data.append(counterBytes(counter))
        return data
    }

    private func counterBytes(_ counter: UInt64) -> Data {
        var data = Data()
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((counter >> UInt64(shift)) & 0xff))
        }
        return data
    }
}
