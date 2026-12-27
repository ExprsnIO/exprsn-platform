#if !os(watchOS)
import Foundation
import LocalAuthentication

/// What the rest of the app may know about the device key.
public struct DeviceKeyInfo: Sendable, Equatable {
    public let publicKeyBase64: String
    public let protection: KeyProtection
    public let isHardwareBacked: Bool

    public init(publicKeyBase64: String, protection: KeyProtection, isHardwareBacked: Bool) {
        self.publicKeyBase64 = publicKeyBase64
        self.protection = protection
        self.isHardwareBacked = isHardwareBacked
    }
}

/// The result of one successful biometric prompt. Signing through it does not
/// prompt again.
public protocol AuthorizedSigner: Sendable {
    /// ECDSA over SHA-256, DER encoded.
    func sign(_ message: Data) throws -> Data
}

/// The seam between app logic and the biometric hardware, so the sign-in flow
/// can be tested without a device.
public protocol DeviceAuthorizing: Sendable {
    func capability() -> BiometricCapability
    func keyInfo() throws -> DeviceKeyInfo?
    func createKey(protection: KeyProtection) throws -> DeviceKeyInfo
    func deleteKey() throws

    /// Prompts the user, then returns a signer bound to that authorization.
    func authorize(reason: String) async throws -> any AuthorizedSigner

    /// Prompts the user without involving the device key. Guards local-only
    /// actions such as revealing a code while signed out.
    func confirmPresence(reason: String) async throws
}

/// `DeviceAuthorizing` backed by LocalAuthentication and the Secure Enclave.
public struct LiveDeviceAuthorizer: DeviceAuthorizing {
    private let keys: DeviceKeyStore

    public init(secrets: any SecretStore) {
        keys = DeviceKeyStore(secrets: secrets)
    }

    public func capability() -> BiometricCapability {
        .current()
    }

    public func keyInfo() throws -> DeviceKeyInfo? {
        try keys.load().map(Self.info)
    }

    public func createKey(protection: KeyProtection) throws -> DeviceKeyInfo {
        Self.info(try keys.create(protection: protection))
    }

    public func deleteKey() throws {
        try keys.delete()
    }

    public func authorize(reason: String) async throws -> any AuthorizedSigner {
        guard let key = try keys.load() else { throw BiometricError.keyInvalidated }
        let context = LAContext()
        try await context.authenticate(key.protection, reason: reason)
        return Signer(key: key, context: context)
    }

    public func confirmPresence(reason: String) async throws {
        try await LAContext().authenticate(.userPresence, reason: reason)
    }

    private static func info(_ key: DeviceKey) -> DeviceKeyInfo {
        DeviceKeyInfo(
            publicKeyBase64: key.publicKeyBase64,
            protection: key.protection,
            isHardwareBacked: key.isHardwareBacked
        )
    }

    /// `LAContext` is not `Sendable`. This wrapper is, because the context is
    /// created here, never shared, and only ever used by one sign-in at a time.
    private final class Signer: AuthorizedSigner, @unchecked Sendable {
        private let key: DeviceKey
        private let context: LAContext

        init(key: DeviceKey, context: LAContext) {
            self.key = key
            self.context = context
        }

        func sign(_ message: Data) throws -> Data {
            try key.signature(for: message, context: context)
        }
    }
}
#endif
