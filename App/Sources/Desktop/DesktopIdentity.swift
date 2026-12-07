import Foundation
import Security
import CryptoKit
import FinanceCore

/// DESKTOP1: the server's TLS identity. One P-256 private key per install, made by the Keychain and
/// never leaving it (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`: not in backups, not on another
/// device, unusable while the iPhone is locked). One self-signed certificate for it, built here
/// (FinanceCore's DER encoder; signed by the Keychain key with `SecKeyCreateSignature`, ECDSA SHA-256),
/// with the current Wi-Fi address as its subjectAltName. The certificate is kept while the address
/// stays the same and it has 30+ days left, so the browser's exception and the fingerprint stay the
/// same on the same network; otherwise it is replaced — this file's ONE `SecItemDelete`, for its own
/// certificate label only (verify.sh). Only Apple crypto: Security (keys, signing, random) and CryptoKit
/// (SHA-256 of the certificate for the fingerprint).
struct DesktopIdentity {
    let identity: SecIdentity
    let certificateDER: [UInt8]

    /// SHA-256 of the certificate (what browsers show as the certificate's fingerprint).
    var sha256: [UInt8] { Array(SHA256.hash(data: Data(certificateDER))) }

    struct Names {
        var keyTag: String
        var certificateLabel: String

        static let production = Names(keyTag: "com.codizard.financetracker.desktop.key",
                                      certificateLabel: "com.codizard.financetracker.desktop.certificate")
        #if DEBUG
        /// App unit tests: their own key and certificate (the real ones are never touched).
        static let tests = Names(keyTag: "com.codizard.financetracker.desktop.tests.key",
                                 certificateLabel: "com.codizard.financetracker.desktop.tests.certificate")
        #endif
    }

    enum Failure: Error, Equatable {
        case keychain(OSStatus)
        case key(String)
        case signature(String)
        case certificate
    }

    static let renewWithin: TimeInterval = 30 * 86_400

    /// The identity for `ipv4` ("192.168.1.20"), made or reused.
    static func load(ipv4: String, names: Names = .production, now: Date = Date()) throws -> DesktopIdentity {
        guard let ipBytes = SelfSignedCertificate.ipv4Bytes(ipv4) else { throw Failure.certificate }
        let key = try privateKey(tag: names.keyTag)
        guard let publicKey = SecKeyCopyPublicKey(key),
              let x963 = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else { throw Failure.key("no public key") }

        if let existing = storedCertificate(label: names.certificateLabel) {
            let der = [UInt8](SecCertificateCopyData(existing) as Data)
            let sameKey = (SecCertificateCopyKey(existing).flatMap { SecKeyCopyExternalRepresentation($0, nil) as Data? }) == x963
            if sameKey, SelfSignedCertificate.ipv4(of: der) == ipBytes,
               let validity = SelfSignedCertificate.validity(of: der), validity.notAfter > now.addingTimeInterval(renewWithin),
               let identity = identity(matching: der) {
                return DesktopIdentity(identity: identity, certificateDER: der)
            }
            // Replace only this app's own desktop certificate (the key stays).
            let status = SecItemDelete([kSecClass: kSecClassCertificate, kSecAttrLabel: names.certificateLabel] as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
        }

        let notBefore = now.addingTimeInterval(-86_400)
        let input = SelfSignedCertificate.Input(
            serial: DesktopRandom.bytes(16), commonName: "My Private Tally on iPhone", notBefore: notBefore,
            notAfter: notBefore.addingTimeInterval(TimeInterval(SelfSignedCertificate.validityDays) * 86_400),
            publicKeyX963: [UInt8](x963), ipv4: ipBytes)
        let tbs = SelfSignedCertificate.tbs(input)
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, Data(tbs) as CFData, &error) as Data? else {
            throw Failure.signature(error.map { "\($0.takeRetainedValue())" } ?? "unknown")
        }
        let der = SelfSignedCertificate.certificate(tbs: tbs, signature: [UInt8](signature))
        guard let certificate = SecCertificateCreateWithData(nil, Data(der) as CFData) else { throw Failure.certificate }
        let status = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: certificate,
                                 kSecAttrLabel: names.certificateLabel,
                                 kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let identity = identity(matching: der) else { throw Failure.keychain(errSecItemNotFound) }
        return DesktopIdentity(identity: identity, certificateDER: der)
    }

    /// The install's key: found by tag, else made in the Keychain (permanent, this device only).
    private static func privateKey(tag: String) throws -> SecKey {
        let tagData = Data(tag.utf8)
        var found: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassKey, kSecAttrApplicationTag: tagData,
                                          kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                                          kSecAttrKeyClass: kSecAttrKeyClassPrivate, kSecReturnRef: true] as CFDictionary, &found)
        if status == errSecSuccess, let found, CFGetTypeID(found) == SecKeyGetTypeID() {
            return found as! SecKey // swiftlint:disable:this force_cast
        }
        guard status == errSecItemNotFound else { throw Failure.keychain(status) }
        var error: Unmanaged<CFError>?
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: true, kSecAttrApplicationTag: tagData,
                                  kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                  kSecAttrLabel: "My Private Tally desktop key"] as [CFString: Any],
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw Failure.key(error.map { "\($0.takeRetainedValue())" } ?? "unknown")
        }
        return key
    }

    private static func storedCertificate(label: String) -> SecCertificate? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassCertificate, kSecAttrLabel: label,
                                          kSecReturnRef: true] as CFDictionary, &found)
        guard status == errSecSuccess, let found, CFGetTypeID(found) == SecCertificateGetTypeID() else { return nil }
        return (found as! SecCertificate) // swiftlint:disable:this force_cast
    }

    /// The Keychain pairs a stored certificate with its private key as an identity; pick ours by its bytes.
    private static func identity(matching der: [UInt8]) -> SecIdentity? {
        var found: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassIdentity, kSecReturnRef: true,
                                          kSecMatchLimit: kSecMatchLimitAll] as CFDictionary, &found)
        guard status == errSecSuccess, let items = found as? [Any] else { return nil }
        for item in items {
            let cf = item as CFTypeRef
            guard CFGetTypeID(cf) == SecIdentityGetTypeID() else { continue }
            let identity = cf as! SecIdentity // swiftlint:disable:this force_cast
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { continue }
            if [UInt8](SecCertificateCopyData(certificate) as Data) == der { return identity }
        }
        return nil
    }
}

/// Cryptographically random bytes from the system (`SecRandomCopyBytes`).
enum DesktopRandom {
    static func bytes(_ count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &out)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return out
    }
}
