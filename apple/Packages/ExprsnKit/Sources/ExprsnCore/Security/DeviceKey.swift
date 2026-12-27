#if !os(watchOS)
import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// This device's sign-in key (ADR-0006): a P-256 key pair whose private half
/// never leaves the device and can only sign after the user passes the local
/// biometric or passcode gate.
///
/// Where the hardware has a Secure Enclave the key is generated inside it and
/// the gate is enforced by the enclave itself. What is stored in the Keychain is
/// then only an opaque handle, useless on any other device.
public struct DeviceKey: Sendable {
    /// What is persisted. For an enclave key `blob` is the enclave's wrapped
    /// handle; for a software key it is the raw private scalar.
    struct Stored: Codable, Sendable {
        enum Kind: String, Codable, Sendable { case secureEnclave, software }
        let kind: Kind
        let blob: Data
        let protection: KeyProtection
        let publicKey: Data
    }

    let stored: Stored

    /// X9.63 uncompressed public key (65 bytes), the form the server stores.
    public var publicKey: Data { stored.publicKey }
    public var publicKeyBase64: String { stored.publicKey.base64EncodedString() }
    public var protection: KeyProtection { stored.protection }
    public var isHardwareBacked: Bool { stored.kind == .secureEnclave }

    /// Lowercase hex SHA-256 of the public key; matches the server's `keyFingerprint`.
    public var fingerprint: String {
        SHA256.hash(data: stored.publicKey).map { String(format: "%02x", $0) }.joined()
    }

    /// Signs `message` (ECDSA over SHA-256, DER encoded) through an already
    /// authenticated context.
    func signature(for message: Data, context: LAContext) throws -> Data {
        do {
            switch stored.kind {
            case .secureEnclave:
                let key = try SecureEnclave.P256.Signing.PrivateKey(
                    dataRepresentation: stored.blob,
                    authenticationContext: context
                )
                return try key.signature(for: message).derRepresentation
            case .software:
                let key = try P256.Signing.PrivateKey(rawRepresentation: stored.blob)
                return try key.signature(for: message).derRepresentation
            }
        } catch {
            throw Self.translate(error)
        }
    }

    /// The enclave reports an invalidated key (biometric set changed) as a
    /// generic authentication failure; give it a name the UI can act on.
    private static func translate(_ error: any Error) -> BiometricError {
        if let error = error as? LAError {
            return BiometricError(error)
        }
        let nsError = error as NSError
        if nsError.domain == NSOSStatusErrorDomain,
           [errSecAuthFailed, errSecItemNotFound, errSecInvalidKeyRef].contains(OSStatus(nsError.code)) {
            return .keyInvalidated
        }
        if let error = error as? CryptoKitError, case .underlyingCoreCryptoError = error {
            return .keyInvalidated
        }
        return .failed(error.localizedDescription)
    }
}

/// Creates, loads, and uses the device key.
public struct DeviceKeyStore: Sendable {
    private static let storageKey = "device-key.v1"
    private let secrets: any SecretStore

    public init(secrets: any SecretStore) {
        self.secrets = secrets
    }

    /// Whether new keys on this hardware are generated inside the Secure Enclave.
    public static var usesSecureEnclave: Bool {
        #if targetEnvironment(simulator)
        // The Simulator reports an enclave but rejects keys that carry a
        // biometric access control ("not supported on iOS Simulator").
        false
        #else
        SecureEnclave.isAvailable
        #endif
    }

    public func load() throws -> DeviceKey? {
        try secrets.value(DeviceKey.Stored.self, for: Self.storageKey).map(DeviceKey.init)
    }

    /// Generates a new key, replacing any existing one.
    ///
    /// `.biometry` binds the key to the biometrics enrolled right now
    /// (`biometryCurrentSet`): adding or removing a face or fingerprint
    /// invalidates it, so someone who learns the passcode cannot enroll their
    /// own face and sign in.
    public func create(protection: KeyProtection) throws -> DeviceKey {
        let stored: DeviceKey.Stored
        if Self.usesSecureEnclave {
            let flags: SecAccessControlCreateFlags = switch protection {
            case .biometry: [.privateKeyUsage, .biometryCurrentSet]
            case .userPresence: [.privateKeyUsage, .userPresence]
            }
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error
            ) else {
                let message = (error?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String }
                throw BiometricError.failed(message ?? "Could not configure key protection.")
            }
            let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            stored = .init(
                kind: .secureEnclave,
                blob: key.dataRepresentation,
                protection: protection,
                publicKey: key.publicKey.x963Representation
            )
        } else {
            // No Secure Enclave: the Simulator, and Intel Macs without a T2
            // chip. The key is a Keychain item gated by an explicit prompt
            // instead of by hardware, and is enrolled as `hardwareBacked: false`.
            let key = P256.Signing.PrivateKey()
            stored = .init(
                kind: .software,
                blob: key.rawRepresentation,
                protection: protection,
                publicKey: key.publicKey.x963Representation
            )
        }
        try secrets.set(stored, for: Self.storageKey)
        return DeviceKey(stored: stored)
    }

    public func delete() throws {
        try secrets.remove(Self.storageKey)
    }
}
#endif
